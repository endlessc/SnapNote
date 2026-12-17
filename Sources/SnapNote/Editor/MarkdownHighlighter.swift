import AppKit
import ImageIO
import SnapNoteCore

struct CheckboxToken {
    let prefixRange: NSRange       // entire "- [ ] " prefix (from bullet marker through trailing spaces)
    let bracketRange: NSRange      // exact range of "[ ]" or "[x]"
    let isChecked: Bool
}

struct InlineImageToken {
    let lineRange: NSRange
    let target: String
    let resolvedURL: URL?
    let thumbnailHeight: CGFloat
}

struct HeadingToken {
    let line: NSRange
    let prefix: NSRange
    let font: NSFont
}

struct CodeBlockToken {
    let range: NSRange
}

struct HighlightResult {
    let headings: [HeadingToken]
    let checkboxes: [CheckboxToken]
    let images: [InlineImageToken]
    let codeBlocks: [CodeBlockToken]
}

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache: NSCache<NSString, NSImage>
    private let dimensionCache: NSCache<NSString, NSValue>

    private init() {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 48
        c.totalCostLimit = 24 * 1024 * 1024 // 24 MB decoded thumbnail cap
        self.cache = c

        let d = NSCache<NSString, NSValue>()
        d.countLimit = 256
        self.dimensionCache = d
    }

    /// Loads a downsampled Retina-crisp thumbnail via ImageIO instead of decoding full-resolution screenshots into RAM.
    func image(for url: URL, maxPixelSize: CGFloat = 760) -> NSImage? {
        let key = "\(url.path)#\(Int(maxPixelSize))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        if let src = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                let byteCost = cgImg.width * cgImg.height * 4
                cache.setObject(nsImg, forKey: key, cost: byteCost)
                return nsImg
            }
        }

        // Fallback for formats ImageIO couldn't thumbnail directly
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        let estCost = Int(max(1, loaded.size.width * loaded.size.height * 4))
        cache.setObject(loaded, forKey: key, cost: estCost)
        return loaded
    }

    /// Reads image dimensions from header metadata without decoding full bitmap pixels.
    private func pixelDimensions(for url: URL) -> CGSize? {
        let key = url.path as NSString
        if let cached = dimensionCache.object(forKey: key) {
            return cached.sizeValue
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let size = (orientation >= 5 && orientation <= 8) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        dimensionCache.setObject(NSValue(size: size), forKey: key)
        return size
    }

    func preferredThumbnailSize(for url: URL, maxWidth: CGFloat, maxHeight: CGFloat = 136) -> CGSize {
        let dims = pixelDimensions(for: url) ?? image(for: url)?.size
        guard let size = dims, size.width > 0, size.height > 0 else {
            return CGSize(width: min(maxWidth, 240), height: 76)
        }
        let ratio = size.width / size.height
        var h = min(maxHeight, size.height)
        var w = h * ratio
        if w > maxWidth {
            w = maxWidth
            h = w / ratio
        }
        h = max(60, min(maxHeight, h))
        return CGSize(width: max(80, w), height: h)
    }
}

@MainActor
enum MarkdownHighlighter {
    private static let headingRegex = try! NSRegularExpression(pattern: #"^(#{1,6})\s+(.*)$"#)
    private static let checkboxRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*+]\s+)(\[[ xX]\])(\s*)(.*)$"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^(\s*(?:[-*+]|\d+\.)\s+)(.*)$"#)
    private static let quoteRegex = try! NSRegularExpression(pattern: #"^(\s*>\s?)(.*)$"#)
    private static let boldRegex = try! NSRegularExpression(pattern: #"(\*\*)([^\*\n]+)(\*\*)"#)
    private static let italicRegex = try! NSRegularExpression(pattern: #"(?<!\*)(\*)([^\*\n]+)(\*)(?!\*)"#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"(`)([^`\n]+)(`)"#)
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s\)\]>\"']+"#)

    // Collapse syntax visually, leaving the original UTF-16 offsets, copy and undo intact.
    static let collapsed: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 0.01),
        .foregroundColor: NSColor.clear
    ]

    static func bodyParagraph(compact: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = compact ? 3 : 6
        return style
    }

    static func apply(
        to storage: NSTextStorage,
        baseFontSize: CGFloat,
        theme: NoteTheme,
        compact: Bool,
        maxImageWidth: CGFloat,
        resolveAttachment: (String) -> URL?
    ) -> HighlightResult {
        let fullString = storage.string
        let nsString = fullString as NSString
        let fullRange = NSRange(location: 0, length: nsString.length)

        let baseFont = NSFont.systemFont(ofSize: baseFontSize, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: baseFontSize, weight: .semibold)
        let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
        let monoFont = NSFont.monospacedSystemFont(ofSize: max(12, baseFontSize - 1), weight: .regular)
        let captionFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)

        let baseParagraph = bodyParagraph(compact: compact)
        let textColor = theme.colors.ink
        let mutedColor = theme.colors.secondary
        let subtleColor = theme.colors.muted
        let accentColor = theme.colors.accent
        let codeBgColor = textColor.withAlphaComponent(0.075)
        let taskFont = NSFont.monospacedSystemFont(ofSize: baseFontSize, weight: .regular)
        var headings: [HeadingToken] = []
        var checkboxes: [CheckboxToken] = []
        var images: [InlineImageToken] = []
        var codeBlocks: [CodeBlockToken] = []

        storage.beginEditing()

        // Reset base attributes cleanly (never touches text characters)
        if fullRange.length > 0 {
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: textColor,
                .paragraphStyle: baseParagraph
            ], range: fullRange)
        }

        var inCodeFence = false
        var codeFenceStart: Int?
        var lineStart = 0

        while lineStart < nsString.length {
            let fullLineRange = nsString.lineRange(for: NSRange(location: lineStart, length: 0))
            var contentRange = fullLineRange
            while contentRange.length > 0 {
                let lastChar = nsString.character(at: NSMaxRange(contentRange) - 1)
                if lastChar == 0x0A || lastChar == 0x0D {
                    contentRange.length -= 1
                } else {
                    break
                }
            }

            let lineText = nsString.substring(with: contentRange)
            let trimmed = lineText.trimmingCharacters(in: .whitespaces)

            // 1. Fenced code block delimiter ```
            if trimmed.hasPrefix("```") {
                let opening = !inCodeFence
                inCodeFence.toggle()
                if opening {
                    codeFenceStart = fullLineRange.location
                } else if let start = codeFenceStart {
                    codeBlocks.append(CodeBlockToken(range: NSRange(location: start, length: NSMaxRange(fullLineRange) - start)))
                    codeFenceStart = nil
                }
                let codePara = NSMutableParagraphStyle()
                codePara.lineSpacing = 3
                codePara.paragraphSpacingBefore = opening ? 6 : 0
                codePara.paragraphSpacing = opening ? 2 : 8
                codePara.firstLineHeadIndent = 12
                codePara.headIndent = 12
                codePara.tailIndent = -12
                storage.addAttributes([
                    .font: monoFont,
                    .foregroundColor: subtleColor,
                    .paragraphStyle: codePara
                ], range: fullLineRange)
                lineStart = NSMaxRange(fullLineRange)
                continue
            }

            if inCodeFence {
                let codePara = NSMutableParagraphStyle()
                codePara.lineSpacing = 3.5
                codePara.paragraphSpacing = 2
                codePara.firstLineHeadIndent = 12
                codePara.headIndent = 12
                codePara.tailIndent = -12
                storage.addAttributes([
                    .font: monoFont,
                    .foregroundColor: textColor.withAlphaComponent(0.92),
                    .paragraphStyle: codePara
                ], range: fullLineRange)
                lineStart = NSMaxRange(fullLineRange)
                continue
            }

            // Keep explicit blank lines, with less vertical space between Markdown blocks.
            if contentRange.length == 0 {
                storage.addAttributes([
                    .font: NSFont.systemFont(ofSize: compact ? 8 : 10),
                    .paragraphStyle: NSParagraphStyle.default
                ], range: fullLineRange)
                lineStart = NSMaxRange(fullLineRange)
                continue
            }

            // 2. Image line ![](attachments/xxx.png) or ![[xxx.png]]
            if let imgTarget = MarkdownLineParser.extractImageTarget(from: lineText) {
                let resolved = resolveAttachment(imgTarget)
                let thumbSize: CGSize
                if let resolved {
                    thumbSize = ThumbnailCache.shared.preferredThumbnailSize(
                        for: resolved,
                        maxWidth: max(180, maxImageWidth)
                    )
                } else {
                    thumbSize = CGSize(width: 220, height: 52)
                }

                let imgPara = NSMutableParagraphStyle()
                imgPara.lineSpacing = 2
                imgPara.paragraphSpacingBefore = 4
                imgPara.paragraphSpacing = thumbSize.height + 16

                storage.addAttributes([
                    .font: captionFont,
                    .foregroundColor: subtleColor,
                    .paragraphStyle: imgPara
                ], range: contentRange)
                if fullLineRange.length > contentRange.length {
                    storage.addAttribute(.paragraphStyle, value: imgPara, range: fullLineRange)
                }

                images.append(InlineImageToken(
                    lineRange: contentRange,
                    target: imgTarget,
                    resolvedURL: resolved,
                    thumbnailHeight: thumbSize.height
                ))

                lineStart = NSMaxRange(fullLineRange)
                continue
            }

            let localRange = NSRange(location: 0, length: contentRange.length)

            // 3. Headings
            if let m = headingRegex.firstMatch(in: lineText, range: localRange) {
                let hashesRange = m.range(at: 1)
                let level = hashesRange.length
                let headingFont = theme.headingFont(level: level, bodySize: baseFontSize)
                let hPara = NSMutableParagraphStyle()
                hPara.lineSpacing = 4
                hPara.paragraphSpacingBefore = level == 1 ? 0 : 6
                hPara.paragraphSpacing = compact ? 1 : 3

                storage.addAttributes([
                    .font: headingFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: hPara
                ], range: contentRange)
                if fullLineRange.length > contentRange.length {
                    storage.addAttribute(.paragraphStyle, value: hPara, range: fullLineRange)
                }

                let prefix = NSRange(location: contentRange.location, length: m.range(at: 2).location)
                headings.append(HeadingToken(line: contentRange, prefix: prefix, font: headingFont))
                storage.addAttributes(collapsed, range: prefix)
            }
            // 4. Keep indentation, collapse the list marker and reserve the bracket width for drawing.
            else if let m = checkboxRegex.firstMatch(in: lineText, range: localRange) {
                func global(_ group: Int) -> NSRange {
                    let r = m.range(at: group)
                    return NSRange(location: contentRange.location + r.location, length: r.length)
                }
                let globalBracket = global(3)
                let globalBody = global(5)
                let isChecked = nsString.substring(with: globalBracket).lowercased() == "[x]"
                storage.addAttributes(collapsed, range: global(2))
                storage.addAttributes([.font: taskFont, .foregroundColor: NSColor.clear], range: globalBracket)
                if global(4).length > 0 { storage.addAttributes(collapsed, range: global(4)) }

                if isChecked && globalBody.length > 0 {
                    storage.addAttributes([
                        .foregroundColor: subtleColor,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: subtleColor.withAlphaComponent(0.8)
                    ], range: globalBody)
                }

                let bulletStart = global(2).location
                let prefixEnd = NSMaxRange(global(4))
                let prefixRange = NSRange(location: bulletStart, length: max(0, prefixEnd - bulletStart))
                checkboxes.append(CheckboxToken(prefixRange: prefixRange, bracketRange: globalBracket, isChecked: isChecked))
            }
            // 5. Bullet / Ordered List
            else if let m = bulletRegex.firstMatch(in: lineText, range: localRange) {
                let markerRange = m.range(at: 1)
                let globalMarker = NSRange(location: contentRange.location + markerRange.location, length: markerRange.length)
                storage.addAttribute(.foregroundColor, value: accentColor.withAlphaComponent(0.75), range: globalMarker)
            }
            // 6. Blockquote
            else if let m = quoteRegex.firstMatch(in: lineText, range: localRange) {
                let qPara = NSMutableParagraphStyle()
                qPara.lineSpacing = 4.5
                qPara.paragraphSpacing = 4
                qPara.firstLineHeadIndent = 10
                qPara.headIndent = 10
                storage.addAttributes([
                    .foregroundColor: mutedColor,
                    .paragraphStyle: qPara
                ], range: contentRange)
                let marker = m.range(at: 1)
                let globalMarker = NSRange(location: contentRange.location + marker.location, length: marker.length)
                storage.addAttribute(.foregroundColor, value: accentColor.withAlphaComponent(0.65), range: globalMarker)
            }

            // Inline styling (Bold, Italic, Inline Code, URLs)
            for m in boldRegex.matches(in: lineText, range: localRange) {
                let openR = NSRange(location: contentRange.location + m.range(at: 1).location, length: m.range(at: 1).length)
                let innerR = NSRange(location: contentRange.location + m.range(at: 2).location, length: m.range(at: 2).length)
                let closeR = NSRange(location: contentRange.location + m.range(at: 3).location, length: m.range(at: 3).length)
                storage.addAttribute(.font, value: boldFont, range: innerR)
                storage.addAttribute(.foregroundColor, value: subtleColor, range: openR)
                storage.addAttribute(.foregroundColor, value: subtleColor, range: closeR)
            }

            for m in italicRegex.matches(in: lineText, range: localRange) {
                let openR = NSRange(location: contentRange.location + m.range(at: 1).location, length: m.range(at: 1).length)
                let innerR = NSRange(location: contentRange.location + m.range(at: 2).location, length: m.range(at: 2).length)
                let closeR = NSRange(location: contentRange.location + m.range(at: 3).location, length: m.range(at: 3).length)
                storage.addAttribute(.font, value: italicFont, range: innerR)
                storage.addAttribute(.foregroundColor, value: subtleColor, range: openR)
                storage.addAttribute(.foregroundColor, value: subtleColor, range: closeR)
            }

            for m in inlineCodeRegex.matches(in: lineText, range: localRange) {
                let fullCodeR = NSRange(location: contentRange.location + m.range.location, length: m.range.length)
                let openR = NSRange(location: contentRange.location + m.range(at: 1).location, length: m.range(at: 1).length)
                let closeR = NSRange(location: contentRange.location + m.range(at: 3).location, length: m.range(at: 3).length)
                storage.addAttributes([
                    .font: monoFont,
                    .backgroundColor: codeBgColor
                ], range: fullCodeR)
                storage.addAttribute(.foregroundColor, value: subtleColor, range: openR)
                storage.addAttribute(.foregroundColor, value: subtleColor, range: closeR)
            }

            for m in urlRegex.matches(in: lineText, range: localRange) {
                let urlStr = (lineText as NSString).substring(with: m.range)
                if let url = URL(string: urlStr) {
                    let globalURL = NSRange(location: contentRange.location + m.range.location, length: m.range.length)
                    storage.addAttributes([
                        .link: url,
                        .foregroundColor: accentColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue
                    ], range: globalURL)
                }
            }

            lineStart = NSMaxRange(fullLineRange)
        }

        // Close unclosed code fence cleanly to EOF so card renders while user is still typing code
        if inCodeFence, let start = codeFenceStart, nsString.length > start {
            codeBlocks.append(CodeBlockToken(range: NSRange(location: start, length: nsString.length - start)))
        }

        storage.endEditing()
        return HighlightResult(headings: headings, checkboxes: checkboxes, images: images, codeBlocks: codeBlocks)
    }
}
