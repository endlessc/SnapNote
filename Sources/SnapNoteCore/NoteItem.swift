import Foundation
import Darwin

public struct DiskFileFingerprint: Equatable, Sendable {
    public let inode: UInt64
    public let mtimeSec: Int64
    public let mtimeNsec: Int64
    public let fileSize: Int64

    public var modificationDate: Date {
        Date(timeIntervalSince1970: Double(mtimeSec) + Double(mtimeNsec) / 1_000_000_000.0)
    }

    public init(inode: UInt64, mtimeSec: Int64, mtimeNsec: Int64, fileSize: Int64) {
        self.inode = inode
        self.mtimeSec = mtimeSec
        self.mtimeNsec = mtimeNsec
        self.fileSize = fileSize
    }

    public static func from(url: URL) -> DiskFileFingerprint? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return DiskFileFingerprint(
            inode: UInt64(st.st_ino),
            mtimeSec: Int64(st.st_mtimespec.tv_sec),
            mtimeNsec: Int64(st.st_mtimespec.tv_nsec),
            fileSize: Int64(st.st_size)
        )
    }
}

public struct NoteItem: Identifiable, Equatable {
    public let id: String // filename within active storage directory, e.g. "2026-12-14-173012.md"
    public var url: URL
    public var content: String {
        didSet {
            if oldValue != content {
                rebuildDerivedCache()
            }
        }
    }
    public var modifiedAt: Date
    public var diskModificationDate: Date?
    public var diskFingerprint: DiskFileFingerprint?
    /// True until the note has been successfully persisted to disk at least once.
    public var isNewDraft: Bool

    // Cached derived fields so search/rendering avoids repeated regex & lowercasing on large vaults
    public private(set) var title: String
    public private(set) var preview: String
    public private(set) var searchableLowercased: String

    public init(
        filename: String,
        url: URL,
        content: String,
        modifiedAt: Date,
        diskModificationDate: Date? = nil,
        diskFingerprint: DiskFileFingerprint? = nil,
        isNewDraft: Bool = false
    ) {
        self.id = filename
        self.url = url.standardizedFileURL
        self.content = content
        self.modifiedAt = modifiedAt
        self.diskModificationDate = diskModificationDate
        self.diskFingerprint = diskFingerprint
        self.isNewDraft = isNewDraft

        let derivedTitle = Self.deriveTitle(from: content)
        self.title = derivedTitle
        self.preview = Self.derivePreview(from: content)
        self.searchableLowercased = (derivedTitle + "\n" + content + "\n" + filename).lowercased()
    }

    private mutating func rebuildDerivedCache() {
        let derivedTitle = Self.deriveTitle(from: content)
        self.title = derivedTitle
        self.preview = Self.derivePreview(from: content)
        self.searchableLowercased = (derivedTitle + "\n" + content + "\n" + id).lowercased()
    }

    public var filename: String { id }

    /// Stable identity across storage directories (directory + filename)
    public var scopedIdentity: String {
        url.standardizedFileURL.path
    }

    public var isEffectivelyEmpty: Bool {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// An editor placeholder, distinct from a real Markdown file whose contents are empty.
    public var isEmptyDraft: Bool { isNewDraft && isEffectivelyEmpty }

    public static func deriveTitle(from content: String) -> String {
        let lines = content.components(separatedBy: .newlines)
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if MarkdownLineParser.extractImageTarget(from: trimmed) != nil {
                continue
            }
            var cleaned = trimmed
            if let range = cleaned.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                cleaned.removeSubrange(range)
            }
            if let range = cleaned.range(of: #"^[-*+]\s+\[[ xX]\]\s*"#, options: .regularExpression) {
                cleaned.removeSubrange(range)
            }
            if let range = cleaned.range(of: #"^[-*+]\s+"#, options: .regularExpression) {
                cleaned.removeSubrange(range)
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespaces)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return "未命名便签"
    }

    public static func derivePreview(from content: String) -> String {
        func isImage(_ text: String) -> Bool {
            text.hasPrefix("![") && MarkdownLineParser.extractImageTarget(from: text) != nil
        }

        var lineCount = 0
        var firstLine = ""
        var snippets: [String] = []
        var codeFence: String?
        var tasks = 0
        var completed = 0
        var firstPending: String?

        // Count tasks across the whole note, but retain at most three ordinary preview lines.
        content.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let marker = line.first else { return }
            lineCount += 1
            if lineCount == 1 { firstLine = line }

            if let fence = codeFence {
                if line.hasPrefix(fence), line.allSatisfy({ $0 == marker }) {
                    codeFence = nil
                }
                return
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                codeFence = String(line.prefix(while: { $0 == marker }))
                return
            }

            var text = line[...]
            if "-*+".contains(marker), text.dropFirst().first?.isWhitespace == true {
                text = text.dropFirst().drop(while: \.isWhitespace)
                let pending = text.hasPrefix("[ ]")
                if pending || text.hasPrefix("[x]") || text.hasPrefix("[X]") {
                    tasks += 1
                    if !pending {
                        completed += 1
                    } else if firstPending == nil {
                        let detail = String(text.dropFirst(3).drop(while: \.isWhitespace))
                        if !detail.isEmpty { firstPending = isImage(detail) ? "[图片]" : detail }
                    }
                }
            }

            if lineCount > 1, tasks == 0, snippets.count < 3 {
                let detail = String(text)
                snippets.append(isImage(detail) ? "[图片]" : detail)
            }
        }

        if lineCount == 0 { return "空白便签" }
        if lineCount == 1 { return isImage(firstLine) ? "[图片]" : "" }
        if tasks > 0 {
            let progress = "\(completed)/\(tasks) 已完成"
            return firstPending.map { progress + " · " + $0 } ?? progress
        }
        return snippets.joined(separator: " · ")
    }

    public var relativeModifiedString: String {
        let cal = Calendar.current
        if cal.isDateInToday(modifiedAt) {
            return "今天 " + Self.timeOnlyFormatter.string(from: modifiedAt)
        } else if cal.isDateInYesterday(modifiedAt) {
            return "昨天 " + Self.timeOnlyFormatter.string(from: modifiedAt)
        } else {
            return Self.monthDayFormatter.string(from: modifiedAt)
        }
    }

    private static let timeOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}

public enum MarkdownLineParser {
    private static let standardImageRegex = try! NSRegularExpression(
        pattern: #"^\s*!\[[^\]]*\]\(([^)]+)\)\s*$"#
    )
    private static let wikiImageRegex = try! NSRegularExpression(
        pattern: #"^\s*!\[\[([^\]|]+)(?:\|[^\]]+)?\]\]\s*$"#
    )

    public static func extractImageTarget(from line: String) -> String? {
        let nsLine = line as NSString
        let range = NSRange(location: 0, length: nsLine.length)

        if let m = standardImageRegex.firstMatch(in: line, range: range), m.numberOfRanges > 1 {
            var target = nsLine.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if target.hasPrefix("<") && target.hasSuffix(">") && target.count >= 2 {
                target = String(target.dropFirst().dropLast())
            }
            return target.removingPercentEncoding ?? target
        }

        if let m = wikiImageRegex.firstMatch(in: line, range: range), m.numberOfRanges > 1 {
            return nsLine.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }

        return nil
    }

    public static func isImageExtension(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext)
    }

    public static func timestampFilename(date: Date = Date(), existingNames: Set<String> = []) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = fmt.string(from: date)
        let first = "\(base).md"
        if !existingNames.contains(first) {
            return first
        }
        var suffix = 2
        while existingNames.contains("\(base)-\(suffix).md") {
            suffix += 1
        }
        return "\(base)-\(suffix).md"
    }

    public static func attachmentFilename(date: Date = Date(), ext: String = "png") -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let rand = String(UUID().uuidString.prefix(6)).lowercased()
        let cleanExt = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(fmt.string(from: date))-\(rand).\(cleanExt.isEmpty ? "png" : cleanExt)"
    }

    /// Safely truncates a filename stem to fit within macOS/APFS 255-byte filename limits (using conservative 240-byte budget).
    public static func conflictCopyFilename(baseFilename: String, counter: Int, maxUTF8Bytes: Int = 240) -> String {
        let rawStem = (baseFilename as NSString).deletingPathExtension
        let ext = ".md"
        let suffix = counter <= 1 ? " (冲突副本)" : " (冲突副本 \(counter))"
        let reservedBytes = suffix.utf8.count + ext.utf8.count
        let stemBudget = max(8, maxUTF8Bytes - reservedBytes)

        var truncatedStem = ""
        var usedBytes = 0
        for ch in rawStem {
            let chBytes = String(ch).utf8.count
            if usedBytes + chBytes > stemBudget {
                break
            }
            truncatedStem.append(ch)
            usedBytes += chBytes
        }
        if truncatedStem.isEmpty {
            truncatedStem = "note"
        }
        return "\(truncatedStem)\(suffix)\(ext)"
    }
}
