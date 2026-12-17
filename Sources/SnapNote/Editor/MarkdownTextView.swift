import AppKit
import SwiftUI
import SnapNoteCore

/// Pure AppKit NSTextView with live Markdown styling, clickable rounded checkboxes,
/// auto-continuing lists, clipboard/drag screenshot pasting, and zero-corruption inline image thumbnails.
final class MarkdownTextView: NSTextView {
    private var baseFontSize: CGFloat = 15
    private var theme = NoteTheme.cream
    private var compact = false
    private var isNotePinned = false
    private var editingHeading: HeadingToken?
    private var editorFocused = false

    func configure(theme: NoteTheme, fontSize: CGFloat, compact: Bool, pinned: Bool) {
        if pinned != isNotePinned {
            isNotePinned = pinned
            needsDisplay = true
        }
        guard theme != self.theme || baseFontSize != fontSize || compact != self.compact else { return }
        self.theme = theme
        baseFontSize = fontSize
        self.compact = compact
        updateAppearance()
        reapplyHighlighting()
    }

    private func updateAppearance() {
        insertionPointColor = theme.colors.accent
        selectedTextAttributes = [.backgroundColor: theme.colors.accent.withAlphaComponent(0.24)]
        linkTextAttributes = [.foregroundColor: theme.colors.accent, .underlineStyle: NSUnderlineStyle.single.rawValue]
        textContainerInset = NSSize(width: 24, height: compact ? 10 : (theme == .cream ? 15 : 20))
    }

    var resolveAttachment: ((String) -> URL?)?
    var onSaveAttachment: ((Data, String) -> String?)?
    var onOpenImagePreview: ((URL) -> Void)?
    var onContentEdited: ((String) -> Void)?
    fileprivate lazy var selectionActions = SelectionActions(editor: self)

    private var highlightResult = HighlightResult(headings: [], checkboxes: [], images: [], codeBlocks: [])
    private var checkboxHitRegions: [(rect: NSRect, token: CheckboxToken)] = []
    private var imageHitRegions: [(rect: NSRect, url: URL)] = []
    private var isRestyling = false

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        drawsBackground = false
        backgroundColor = .clear
        textContainer?.lineFragmentPadding = 0
        updateAppearance()
        NotificationCenter.default.addObserver(
            self, selector: #selector(selectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: self
        )

        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reapplyHighlighting()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 1
        super.setFrameSize(newSize)
        if widthChanged {
            reapplyHighlighting()
        }
    }

    // MARK: - Live Highlighting (Chinese IME Safe)

    func reapplyHighlighting() {
        guard !isRestyling, !hasMarkedText(), let storage = textStorage else { return }
        isRestyling = true
        defer { isRestyling = false }

        let maxImgW = max(180, bounds.width - textContainerInset.width * 2 - 8)
        highlightResult = MarkdownHighlighter.apply(
            to: storage,
            baseFontSize: baseFontSize,
            theme: theme,
            compact: compact,
            maxImageWidth: maxImgW,
            resolveAttachment: { [weak self] target in
                self?.resolveAttachment?(target)
            }
        )

        editingHeading = nil
        refreshHeadingPrefix(in: storage)
        typingAttributes = [
            .font: NSFont.systemFont(ofSize: baseFontSize),
            .foregroundColor: theme.colors.ink,
            .paragraphStyle: MarkdownHighlighter.bodyParagraph(compact: compact)
        ]
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        editorFocused = true
        selectionChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        editorFocused = false
        selectionChanged()
        return true
    }

    @objc private func selectionChanged() {
        selectionActions.dismiss()
        selectionActions.refresh()
        guard !isRestyling, !hasMarkedText(), let storage = textStorage else { return }
        isRestyling = true
        defer { isRestyling = false }
        refreshHeadingPrefix(in: storage)
    }

    // Moving the caret touches only the previous and current Markdown prefixes.
    private func refreshHeadingPrefix(in storage: NSTextStorage) {
        let selection = selectedRange()
        let current = editorFocused ? highlightResult.headings.first {
            selection.location >= $0.line.location && NSMaxRange(selection) <= NSMaxRange($0.line)
        } : nil
        guard editingHeading?.prefix != current?.prefix else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        if let last = editingHeading, NSMaxRange(last.prefix) <= storage.length {
            storage.addAttributes(MarkdownHighlighter.collapsed, range: last.prefix)
        }
        if let current, NSMaxRange(current.prefix) <= storage.length {
            storage.addAttributes([.font: current.font, .foregroundColor: theme.colors.muted], range: current.prefix)
        }
        editingHeading = current
        needsDisplay = true
    }

    override func didChangeText() {
        super.didChangeText()
        selectionActions.dismiss()
        guard !hasMarkedText() else { return }
        reapplyHighlighting()
        selectionActions.textChanged()
        onContentEdited?(string)
    }

    override func unmarkText() {
        super.unmarkText()
        reapplyHighlighting()
        selectionActions.textChanged()
        onContentEdited?(string)
    }

    // MARK: - Custom Background Drawing (Full-Width Rounded Code Block Cards)

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)

        guard let lm = layoutManager, textContainer != nil, !highlightResult.codeBlocks.isEmpty else { return }
        let origin = textContainerOrigin
        let maxLen = (string as NSString).length
        let cardX = textContainerInset.width
        let cardW = max(80, bounds.width - textContainerInset.width * 2)

        for block in highlightResult.codeBlocks {
            guard block.range.location < maxLen, NSMaxRange(block.range) <= maxLen, block.range.length > 0 else { continue }
            let glyphRange = lm.glyphRange(forCharacterRange: block.range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }

            var unionRect = NSRect.null
            lm.enumerateLineFragments(forGlyphRange: glyphRange) { lineRect, _, _, _, _ in
                unionRect = unionRect.union(lineRect)
            }
            guard !unionRect.isNull else { continue }

            let cardRect = NSRect(
                x: cardX,
                y: origin.y + unionRect.minY - 3,
                width: cardW,
                height: unionRect.height + 6
            )
            guard cardRect.intersects(rect) else { continue }

            let path = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
            theme.colors.ink.withAlphaComponent(theme == .graphite ? 0.075 : 0.045).setFill()
            path.fill()
            theme.colors.ink.withAlphaComponent(0.09).setStroke()
            path.lineWidth = 0.8
            path.stroke()
        }
    }

    // MARK: - Custom Drawing (Placeholder, Checkboxes, Inline Image Thumbnails)

    override func draw(_ dirtyRect: NSRect) {
        // NSTextView clips its drawing to the text container, excluding our link gutter.
        NSGraphicsContext.saveGraphicsState()
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()

        let origin = textContainerOrigin
        if string.isEmpty && !hasMarkedText() {
            let font = theme == .cream ? NSFont(name: "STSongti-SC-Regular", size: baseFontSize + 10) : nil
            let prompt = font ?? NSFont.systemFont(ofSize: baseFontSize + 5, weight: .medium)
            ("写下想法…" as NSString).draw(
                at: NSPoint(x: origin.x + 2, y: origin.y),
                withAttributes: [.font: prompt, .foregroundColor: theme.colors.muted]
            )

            let hintY = origin.y + prompt.pointSize + (compact ? 18 : 24)
            let keyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: theme.colors.secondary
            ]
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: theme.colors.muted
            ]
            let hints: [(String, String)] = compact
                ? [("⌘V", "贴图"), ("- [ ]", "待办")]
                : [("⌘V", "贴图"), ("- [ ]", "待办"), ("#", "标题")]

            var cursorX = origin.x + 2
            for (key, desc) in hints {
                let keySize = (key as NSString).size(withAttributes: keyAttrs)
                let pillRect = NSRect(x: cursorX, y: hintY, width: ceil(keySize.width) + 10, height: 19)
                theme.colors.muted.withAlphaComponent(0.10).setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
                (key as NSString).draw(
                    at: NSPoint(x: pillRect.minX + 5, y: pillRect.midY - keySize.height / 2),
                    withAttributes: keyAttrs
                )

                let descSize = (desc as NSString).size(withAttributes: labelAttrs)
                let descX = pillRect.maxX + 5
                (desc as NSString).draw(
                    at: NSPoint(x: descX, y: pillRect.midY - descSize.height / 2),
                    withAttributes: labelAttrs
                )
                cursorX = descX + ceil(descSize.width) + 14
            }
        }

        guard let lm = layoutManager, let tc = textContainer else { return }
        selectionActions.drawMarkers(in: dirtyRect)
        if isNotePinned && !hasMarkedText() {
            drawBookmark(layout: lm)
        }

        // 2. Draw crisp native macOS rounded checkboxes over [ ] / [x] (proportionally scaled to fontSize)
        checkboxHitRegions.removeAll(keepingCapacity: true)
        let boxSize = round(baseFontSize * 1.08)
        for token in highlightResult.checkboxes {
            let maxLen = (string as NSString).length
            guard NSMaxRange(token.bracketRange) <= maxLen else { continue }
            let glyphRange = lm.glyphRange(forCharacterRange: token.bracketRange, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            rect.origin.x += origin.x
            rect.origin.y += origin.y

            let boxRect = NSRect(
                x: rect.minX,
                y: rect.midY - boxSize / 2,
                width: boxSize,
                height: boxSize
            )
            checkboxHitRegions.append((boxRect.insetBy(dx: -4, dy: -4), token))

            guard boxRect.intersects(dirtyRect) else { continue }
            let path = theme == .cream ? NSBezierPath(ovalIn: boxRect)
                : NSBezierPath(roundedRect: boxRect, xRadius: 4.5, yRadius: 4.5)
            if token.isChecked {
                theme.colors.accent.setFill()
                path.fill()

                // Crisp checkmark scaled to boxSize
                let check = NSBezierPath()
                check.move(to: NSPoint(x: boxRect.minX + boxSize * 0.24, y: boxRect.midY + boxSize * 0.02))
                check.line(to: NSPoint(x: boxRect.minX + boxSize * 0.42, y: boxRect.midY + boxSize * 0.20))
                check.line(to: NSPoint(x: boxRect.maxX - boxSize * 0.22, y: boxRect.midY - boxSize * 0.19))
                check.lineWidth = max(1.6, boxSize * 0.11)
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                (theme == .graphite ? theme.colors.paper : NSColor.white).setStroke()
                check.stroke()
            } else {
                theme.colors.checkbox.setStroke()
                path.lineWidth = 1.25
                path.stroke()
            }
        }

        // 3. Draw inline rounded image thumbnails directly beneath image syntax lines
        imageHitRegions.removeAll(keepingCapacity: true)
        let maxThumbWidth = max(180, bounds.width - textContainerInset.width * 2 - 8)

        for imgToken in highlightResult.images {
            let maxLen = (string as NSString).length
            guard NSMaxRange(imgToken.lineRange) <= maxLen, imgToken.lineRange.length > 0 else { continue }
            let glyphRange = lm.glyphRange(forCharacterRange: imgToken.lineRange, actualCharacterRange: nil)
            var lineRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            lineRect.origin.x += origin.x
            lineRect.origin.y += origin.y

            let cardTop = lineRect.maxY + 6

            if let url = imgToken.resolvedURL, let image = ThumbnailCache.shared.image(for: url) {
                let thumbSize = ThumbnailCache.shared.preferredThumbnailSize(for: url, maxWidth: maxThumbWidth)
                let thumbRect = NSRect(
                    x: textContainerInset.width + 2,
                    y: cardTop,
                    width: thumbSize.width,
                    height: thumbSize.height
                )
                imageHitRegions.append((thumbRect, url))

                guard thumbRect.intersects(dirtyRect) else { continue }

                NSGraphicsContext.saveGraphicsState()
                let clip = NSBezierPath(roundedRect: thumbRect, xRadius: 10, yRadius: 10)
                clip.addClip()
                image.draw(in: thumbRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
                NSGraphicsContext.restoreGraphicsState()

                // Subtle hairline border around thumbnail
                let border = NSBezierPath(roundedRect: thumbRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
                theme.colors.ink.withAlphaComponent(0.14).setStroke()
                border.lineWidth = 1
                border.stroke()
            } else {
                // Missing attachment subtle placeholder badge
                let missRect = NSRect(x: textContainerInset.width + 2, y: cardTop, width: min(260, maxThumbWidth), height: 42)
                guard missRect.intersects(dirtyRect) else { continue }
                let path = NSBezierPath(roundedRect: missRect, xRadius: 8, yRadius: 8)
                theme.colors.ink.withAlphaComponent(0.05).setFill()
                path.fill()
                theme.colors.ink.withAlphaComponent(0.12).setStroke()
                path.lineWidth = 1
                path.stroke()

                let label = "未找到图片：\(imgToken.target)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12),
                    .foregroundColor: theme.colors.secondary
                ]
                (label as NSString).draw(at: NSPoint(x: missRect.minX + 12, y: missRect.minY + 13), withAttributes: attrs)
            }
        }
    }

    // Paint the bookmark beside the first line only when it fits comfortably on the right;
    // the header bar already shows the permanent bookmark indicator when scrolled or on full-width titles.
    private func drawBookmark(layout: NSLayoutManager) {
        guard layout.numberOfGlyphs > 0,
              let symbol = NSImage(systemSymbolName: "bookmark.fill", accessibilityDescription: "已置顶") else { return }
        let style = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [theme.colors.accent]))
        guard let bookmark = symbol.withSymbolConfiguration(style) else { return }
        let line = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        let trailing = textContainerOrigin.x + line.maxX + 8
        guard trailing + bookmark.size.width < bounds.width - textContainerInset.width + 6 else { return }
        let y = textContainerOrigin.y + line.midY - bookmark.size.height / 2
        bookmark.draw(in: NSRect(origin: NSPoint(x: trailing, y: y), size: bookmark.size),
                      from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
    }

    // MARK: - Smooth Caret Navigation Across Collapsed Checkbox Prefixes

    override func moveRight(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0,
           let token = highlightResult.checkboxes.first(where: {
               sel.location >= $0.prefixRange.location && sel.location < NSMaxRange($0.prefixRange)
           }) {
            setSelectedRange(NSRange(location: NSMaxRange(token.prefixRange), length: 0))
            return
        }
        super.moveRight(sender)
    }

    override func moveLeft(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0,
           let token = highlightResult.checkboxes.first(where: {
               sel.location > $0.prefixRange.location && sel.location <= NSMaxRange($0.prefixRange)
           }) {
            setSelectedRange(NSRange(location: token.prefixRange.location, length: 0))
            return
        }
        super.moveLeft(sender)
    }

    // MARK: - Mouse Interaction (Click Checkbox / Click Inline Image / Hover Cursor)

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        selectionActions.performShortcut(event) || super.performKeyEquivalent(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // Capture before AppKit can select the word under a contextual click.
        let items = selectionActions.menuItems(for: event)
        let standard = super.menu(for: event)
        guard !items.isEmpty else { return standard }
        let result = standard?.copy() as? NSMenu ?? NSMenu()
        if result.numberOfItems > 0 { result.insertItem(.separator(), at: 0) }
        for (index, item) in items.enumerated() { result.insertItem(item, at: index) }
        return result
    }

    override func mouseDown(with event: NSEvent) {
        selectionActions.dismiss()
        let point = convert(event.locationInWindow, from: nil)

        // 1. Check inline checkbox hit
        for region in checkboxHitRegions where region.rect.contains(point) {
            toggleCheckbox(token: region.token)
            return
        }

        // 2. Check inline image thumbnail hit -> Open Quick Look / Lightbox preview
        for region in imageHitRegions where region.rect.contains(point) {
            onOpenImagePreview?(region.url)
            return
        }

        // 3. Direct click on URL link (verify point actually lands on the link glyph box, not trailing whitespace)
        if let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 {
            let textPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            var fraction: CGFloat = 0
            let glyphIndex = lm.glyphIndex(for: textPoint, in: tc, fractionOfDistanceThroughGlyph: &fraction)
            if glyphIndex < lm.numberOfGlyphs {
                let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: tc)
                if glyphRect.contains(textPoint) {
                    let charIndex = lm.characterIndexForGlyph(at: glyphIndex)
                    if charIndex < storage.length,
                       let url = storage.attribute(.link, at: charIndex, effectiveRange: nil) as? URL {
                        NSWorkspace.shared.open(url)
                        return
                    }
                }
            }
        }

        super.mouseDown(with: event)
        if selectedRange().length == 0 { selectionActions.clickedLine() }
        else { selectionActions.refresh() }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for region in checkboxHitRegions {
            addCursorRect(region.rect, cursor: .pointingHand)
        }
        for region in imageHitRegions {
            addCursorRect(region.rect, cursor: .pointingHand)
        }
    }

    private func toggleCheckbox(token: CheckboxToken) {
        let replacement = token.isChecked ? "[ ]" : "[x]"
        guard shouldChangeText(in: token.bracketRange, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: token.bracketRange, with: replacement)
        didChangeText()
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Auto-Continuing Lists on Enter & Smart Backspace

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length == 0 else {
            super.insertNewline(sender)
            return
        }

        let nsStr = string as NSString
        let lineRange = nsStr.lineRange(for: NSRange(location: sel.location, length: 0))
        let lineText = nsStr.substring(with: lineRange).trimmingCharacters(in: .newlines)

        // 1. Checkbox line "- [ ] " or "- [x] "
        if let m = try? NSRegularExpression(pattern: #"^(\s*)([-*+])\s+\[[ xX]\]\s*(.*)$"#)
            .firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length)) {
            let nsLine = lineText as NSString
            let indent = nsLine.substring(with: m.range(at: 1))
            let bullet = nsLine.substring(with: m.range(at: 2))
            let body = nsLine.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)

            if body.isEmpty {
                // Exit empty checkbox item cleanly
                let replaceRange = NSRange(location: lineRange.location, length: (lineText as NSString).length)
                if shouldChangeText(in: replaceRange, replacementString: "") {
                    textStorage?.replaceCharacters(in: replaceRange, with: "")
                    didChangeText()
                }
                return
            } else {
                let continuation = "\n\(indent)\(bullet) [ ] "
                if shouldChangeText(in: sel, replacementString: continuation) {
                    textStorage?.replaceCharacters(in: sel, with: continuation)
                    setSelectedRange(NSRange(location: sel.location + (continuation as NSString).length, length: 0))
                    didChangeText()
                }
                return
            }
        }

        // 2. Unordered list "- " / "* "
        if let m = try? NSRegularExpression(pattern: #"^(\s*)([-*+])\s+(.*)$"#)
            .firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length)) {
            let nsLine = lineText as NSString
            let indent = nsLine.substring(with: m.range(at: 1))
            let bullet = nsLine.substring(with: m.range(at: 2))
            let body = nsLine.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)

            if body.isEmpty {
                let replaceRange = NSRange(location: lineRange.location, length: (lineText as NSString).length)
                if shouldChangeText(in: replaceRange, replacementString: "") {
                    textStorage?.replaceCharacters(in: replaceRange, with: "")
                    didChangeText()
                }
                return
            } else {
                let continuation = "\n\(indent)\(bullet) "
                if shouldChangeText(in: sel, replacementString: continuation) {
                    textStorage?.replaceCharacters(in: sel, with: continuation)
                    setSelectedRange(NSRange(location: sel.location + (continuation as NSString).length, length: 0))
                    didChangeText()
                }
                return
            }
        }

        // 3. Ordered list "1. "
        if let m = try? NSRegularExpression(pattern: #"^(\s*)(\d+)\.\s+(.*)$"#)
            .firstMatch(in: lineText, range: NSRange(location: 0, length: (lineText as NSString).length)) {
            let nsLine = lineText as NSString
            let indent = nsLine.substring(with: m.range(at: 1))
            let num = Int(nsLine.substring(with: m.range(at: 2))) ?? 1
            let body = nsLine.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)

            if body.isEmpty {
                let replaceRange = NSRange(location: lineRange.location, length: (lineText as NSString).length)
                if shouldChangeText(in: replaceRange, replacementString: "") {
                    textStorage?.replaceCharacters(in: replaceRange, with: "")
                    didChangeText()
                }
                return
            } else {
                let continuation = "\n\(indent)\(num + 1). "
                if shouldChangeText(in: sel, replacementString: continuation) {
                    textStorage?.replaceCharacters(in: sel, with: continuation)
                    setSelectedRange(NSRange(location: sel.location + (continuation as NSString).length, length: 0))
                    didChangeText()
                }
                return
            }
        }

        super.insertNewline(sender)
    }

    // MARK: - Paste & Drag-Drop Images (PixPin / Screenshot Seamless Support)

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if handleImagePasteboard(pb) {
            return
        }
        // Always paste plain text cleanly (avoid pasting ugly web HTML fonts)
        pasteAsPlainText(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        selectionActions.dismiss()
        if hasImageInPasteboard(sender.draggingPasteboard) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if handleImagePasteboard(sender.draggingPasteboard) {
            return true
        }
        return super.performDragOperation(sender)
    }

    private func hasImageInPasteboard(_ pb: NSPasteboard) -> Bool {
        if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
            return true
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            return urls.contains { MarkdownLineParser.isImageExtension($0.path) }
        }
        return false
    }

    private func handleImagePasteboard(_ pb: NSPasteboard) -> Bool {
        guard let onSaveAttachment else { return false }

        // 1. Direct PNG data (PixPin, macOS screenshots, browsers)
        if let pngData = pb.data(forType: .png) {
            if let mdLink = onSaveAttachment(pngData, "png") {
                insertImageMarkdown(mdLink)
                return true
            }
        }

        // 2. Copied/dragged image file URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let imageURLs = urls.filter { MarkdownLineParser.isImageExtension($0.path) }
            if !imageURLs.isEmpty {
                var insertedAny = false
                for url in imageURLs {
                    if let data = try? Data(contentsOf: url) {
                        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
                        if let mdLink = onSaveAttachment(data, ext) {
                            insertImageMarkdown(mdLink)
                            insertedAny = true
                        }
                    }
                }
                if insertedAny { return true }
            }
        }

        // 3. TIFF image data -> convert to PNG cleanly
        if let tiffData = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            if let mdLink = onSaveAttachment(pngData, "png") {
                insertImageMarkdown(mdLink)
                return true
            }
        }

        return false
    }

    private func insertImageMarkdown(_ mdLink: String) {
        let sel = selectedRange()
        let nsStr = string as NSString
        var prefix = ""
        if sel.location > 0 {
            let prevChar = nsStr.character(at: sel.location - 1)
            if prevChar != 0x0A {
                prefix = "\n"
            }
        }
        let insertion = "\(prefix)\(mdLink)\n"
        guard shouldChangeText(in: sel, replacementString: insertion) else { return }
        textStorage?.replaceCharacters(in: sel, with: insertion)
        let newCaret = sel.location + (insertion as NSString).length
        setSelectedRange(NSRange(location: newCaret, length: 0))
        didChangeText()
        scrollRangeToVisible(NSRange(location: newCaret, length: 0))
    }
}

// MARK: - SwiftUI Bridge

// NSClipView can preserve a sideways scroll offset when the panel shrinks while
// TextKit reflows. This editor wraps to the viewport and only scrolls vertically.
private final class EditorScrollView: NSScrollView {
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        (documentView as? MarkdownTextView)?.selectionActions.refresh()
    }

    override func layout() {
        super.layout()
        let clip = contentView
        guard let editor = documentView, clip.bounds.width > 0 else { return }
        if abs(editor.frame.width - clip.bounds.width) > 0.5 {
            editor.setFrameSize(NSSize(width: clip.bounds.width, height: editor.frame.height))
        }
        if clip.bounds.minX != 0 {
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY))
            reflectScrolledClipView(clip)
        }
    }
}

struct MarkdownEditorView: NSViewRepresentable {
    let noteIdentity: String
    let text: String
    let reloadRevision: Int
    let fontSize: CGFloat
    let compact: Bool
    let isNotePinned: Bool
    @Environment(\.noteTheme) private var theme
    let focusTrigger: Int
    let isActive: Bool
    let linkedEntries: [JournalEntry]
    let revealSelection: NSRange?
    let revealRevision: Int
    let onCapture: (String, Int) -> Void
    let onSchedule: (String, Int) -> Void
    let onReveal: (JournalEntry) -> Void
    let resolveAttachment: (String) -> URL?
    let onSaveAttachment: (Data, String) -> String?
    let onOpenImagePreview: (URL) -> Void
    let onTextChange: (String) -> Void

    final class Coordinator: NSObject {
        var lastNoteIdentity: String = ""
        var lastReloadRevision: Int = -1
        var lastFocusTrigger: Int = -1
        var lastRevealRevision = 0
        weak var textView: MarkdownTextView?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = EditorScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 420))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        // Explicitly create TextKit 1 stack so boundingRect(forGlyphRange:) for checkboxes & inline thumbnails is rock-solid
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: 380, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let tv = MarkdownTextView(frame: NSRect(origin: .zero, size: scrollView.contentSize), textContainer: textContainer)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.configure(theme: theme, fontSize: fontSize, compact: compact, pinned: isNotePinned)
        tv.resolveAttachment = resolveAttachment
        tv.onSaveAttachment = onSaveAttachment
        tv.onOpenImagePreview = onOpenImagePreview
        tv.onContentEdited = onTextChange

        tv.string = text
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        tv.reapplyHighlighting()

        scrollView.documentView = tv
        context.coordinator.textView = tv
        context.coordinator.lastNoteIdentity = noteIdentity
        context.coordinator.lastReloadRevision = reloadRevision
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }

        tv.resolveAttachment = resolveAttachment
        tv.onSaveAttachment = onSaveAttachment
        tv.onOpenImagePreview = onOpenImagePreview
        tv.onContentEdited = onTextChange

        tv.configure(theme: theme, fontSize: fontSize, compact: compact, pinned: isNotePinned)

        let switchedNote = context.coordinator.lastNoteIdentity != noteIdentity
        let reloadedExternally = context.coordinator.lastReloadRevision != reloadRevision

        // Always isolate undo stack when switching notes (even when two notes have identical text)
        if switchedNote || reloadedExternally {
            context.coordinator.lastNoteIdentity = noteIdentity
            context.coordinator.lastReloadRevision = reloadRevision

            if switchedNote {
                tv.undoManager?.removeAllActions()
            }

            if tv.string != text {
                tv.string = text
                tv.undoManager?.removeAllActions()
                tv.reapplyHighlighting()
                tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            } else if switchedNote {
                tv.reapplyHighlighting()
                tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            }
        }

        // A hidden AppKit text view can still receive key events through the responder chain.
        if !isActive, tv.window?.firstResponder === tv {
            tv.window?.makeFirstResponder(nil)
        }
        if tv.isEditable != isActive { tv.isEditable = isActive }
        tv.selectionActions.capture = onCapture
        tv.selectionActions.schedule = onSchedule
        tv.selectionActions.reveal = onReveal
        tv.selectionActions.configure(identity: noteIdentity, entries: linkedEntries, theme: theme,
                                      reloaded: switchedNote || reloadedExternally)
        let coordinator = context.coordinator
        let reveal = coordinator.lastRevealRevision != revealRevision
        if isActive && (coordinator.lastFocusTrigger != focusTrigger || reveal) {
            coordinator.lastRevealRevision = revealRevision
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async { [weak tv, weak coordinator] in
                guard let tv, tv.isEditable, coordinator?.lastNoteIdentity == noteIdentity,
                      coordinator?.lastRevealRevision == revealRevision else { return }
                tv.window?.makeFirstResponder(tv)
                if reveal, let range = revealSelection, !tv.hasMarkedText(),
                   range.location >= 0, range.length > 0, range.location <= (tv.string as NSString).length - range.length {
                    tv.setSelectedRange(range)
                    tv.scrollRangeToVisible(range)
                }
            }
        }
    }
}
