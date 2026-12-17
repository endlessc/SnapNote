import CryptoKit
import Darwin
import Foundation

/// Bound to the original notebook and the exact state after a coordinated move.
public struct JournalMoveReceipt: Sendable {
    public let original: JournalEntry
    public let destination: JournalEntry
    fileprivate let root: URL
    fileprivate let sourceBefore: String
    fileprivate let sourceAfter: String
    fileprivate let targetBefore: String?
    fileprivate let targetAfter: String

    /// Only the prompt dismissal belongs to the move. Derive the expected bytes from
    /// the receipt, never from the file on disk, so other edits still block undo.
    func acceptingSkip(of entry: JournalEntry, updated: JournalEntry) -> Self? {
        guard entry == destination, entry.isStepSuggested, updated.plan.skipped,
              updated.id == entry.id, updated.transferID == entry.transferID,
              let target = JournalMarkdown.replacing(entry, in: targetAfter, with: updated.rawLine)
        else { return nil }
        return Self(original: original, destination: updated, root: root,
                    sourceBefore: sourceBefore, sourceAfter: sourceAfter,
                    targetBefore: targetBefore, targetAfter: target)
    }
}

/// These receipts cannot be retried, unlike a transient coordination or write failure.
enum JournalUndoConflict: LocalizedError {
    case changed, preexisting

    var errorDescription: String? {
        switch self {
        case .changed: return "迁移后的日记已更改，无法安全撤销。请刷新后核对。"
        case .preexisting: return "目标任务在本次操作前已存在，无法安全撤销。"
        }
    }
}

private struct JournalFileError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }

    static let invalidPath = JournalFileError("子弹笔记路径无效或包含符号链接，请检查存储目录。")
    static let stale = JournalFileError("这条记录已在其他地方更改，请刷新后重试。")
}

/// A journal stays bound to its notebook, even while the UI switches directories.
public actor JournalFiles {
    private let root: URL
    private let folder: URL
    private let files = FileManager.default

    public init(root: URL) {
        self.root = root
        self.folder = root.appendingPathComponent("子弹笔记", isDirectory: true)
    }

    public func load(_ day: String) throws -> String {
        let url = try file(for: day)
        guard try folderExists() else { return "" }
        return try coordinated(url, .read) { try read(url) }
    }

    public func days() throws -> [String] {
        guard try folderExists() else { return [] }
        return try coordinated(folder, .read) { try dayKeys() }
    }

    private func dayKeys(localOnly: Bool = false) throws -> [String] {
        guard try folderExists() else { return [] }
        let names = try files.contentsOfDirectory(atPath: folder.path)
        var days = Set<String>()
        for name in names {
            try Task.checkCancellation()
            let day: String
            if name.hasSuffix(".md") {
                day = String(name.dropLast(3))
            } else if !localOnly, name.hasPrefix("."), name.hasSuffix(".md.icloud") {
                // Include evicted days so review and search can report incomplete results.
                day = String(name.dropFirst().dropLast(".md.icloud".count))
            } else {
                continue
            }
            guard JournalMarkdown.isValidDay(day) else { continue }
            // A passive lookup checks each file independently while reading it.
            if !localOnly, try itemType(folder.appendingPathComponent(name, isDirectory: false)) != .typeRegular {
                continue
            }
            days.insert(day)
        }
        return days.sorted(by: >)
    }

    private func ensureFolder() throws {
        if try !folderExists() {
            try coordinated(folder, .write) {
                if try !folderExists() {
                    try files.createDirectory(at: folder, withIntermediateDirectories: false)
                }
            }
        }
    }

    public func linkedEntries(filename: String) throws -> [JournalEntry] {
        guard JournalSource.validFilename(filename) else { throw JournalFileError.invalidPath }
        return try linkedEntries(filename: filename, days: days(), readDay: load)
    }

    /// Passive editor badges must not trigger a download or hide good links because one day is damaged.
    public func availableLinks(filename: String) throws -> [JournalEntry] {
        try Task.checkCancellation()
        guard JournalSource.validFilename(filename) else { throw JournalFileError.invalidPath }
        guard try folderExists() else { return [] }
        return try coordinated(folder, .metadata) {
            try linkedEntries(filename: filename, days: dayKeys(localOnly: true)) { key in
                (try? read(file(for: key), localOnly: true)) ?? ""
            }
        }
    }

    private func linkedEntries(
        filename: String, days: [String], readDay: (String) throws -> String
    ) throws -> [JournalEntry] {
        var result: [JournalEntry] = []
        for day in days {
            try Task.checkCancellation()
            let text = try readDay(day)
            guard text.contains("<!-- snapnote-source:") else { continue }
            result += JournalMarkdown.entries(in: text, day: day).filter {
                $0.source?.filename == filename && [.task, .done, .cancelled].contains($0.kind)
            }
        }
        return result
    }

    public func capture(_ source: JournalSource, on day: String, sourceText: String? = nil) throws -> JournalEntry {
        let url = try file(for: day)
        guard source.isValid else { throw JournalFileError("来源便签或选中的文字无效。") }
        let selection = sourceText.flatMap { source.range(in: $0) }
        if sourceText != nil && selection == nil {
            throw JournalFileError("选区已变化，请重新选择文字。")
        }
        let line = JournalMarkdown.line(kind: .task, text: source.quote, source: source)
        guard JournalMarkdown.entries(in: line, day: day).first?.source == source else {
            throw JournalFileError("无法将选中文字保存为任务，请检查注释是否完整。")
        }
        try ensureFolder()
        // Claim the folder as well as the destination so two captures on different days
        // cannot both decide that the same selection has no existing task.
        return try coordinated(folder, .transfer(url)) {
            let matches = try linkedEntries(filename: source.filename, days: dayKeys()) { key in
                try read(file(for: key))
            }.filter { entry in
                guard let previous = entry.source, previous.quote == source.quote else { return false }
                // Resolve both anchors against the same editor snapshot, independent of badge loading.
                if let sourceText, let selection { return previous.range(in: sourceText) == selection }
                return previous.location == source.location
            }
            if let existing = matches.first(where: { $0.kind == .task }) ?? matches.first(where: { $0.kind == .done }) {
                return existing
            }
            let content = try read(url)
            let (revised, entry) = try appending(line, day: day, to: content)
            try write(revised, to: url, replacing: content)
            return entry
        }
    }

    public func append(_ text: String, kind: JournalKind, to day: String) throws {
        let url = try file(for: day)
        let line = try checkedLine(text, kind: kind, day: day)
        try ensureFolder()
        try coordinated(url, .write) {
            let content = try read(url)
            let (revised, _) = try appending(line, day: day, to: content)
            try write(revised, to: url, replacing: content)
        }
    }

    @discardableResult
    public func change(_ entry: JournalEntry, to kind: JournalKind, text: String) throws -> JournalEntry {
        try update(entry, kind: kind, text: text, plan: entry.plan)
    }

    @discardableResult
    public func updateStep(_ entry: JournalEntry, text: String?, done: Bool = false) throws -> JournalEntry {
        guard entry.kind == .task else { throw JournalFileError("请在未完成的任务上修改下一步。") }
        var plan = JournalPlan(deferrals: entry.deferrals)
        if let text {
            let step = text.trimmingCharacters(in: .whitespaces)
            guard !step.isEmpty, step.rangeOfCharacter(from: .newlines) == nil,
                  !step.contains("<!-- snapnote-") else {
                throw JournalFileError("请输入一条非空的单行步骤。")
            }
            plan.step = step
            plan.done = done
        } else {
            plan.skipped = true
        }
        return try update(entry, kind: entry.kind, text: entry.text, plan: plan)
    }

    private func update(_ entry: JournalEntry, kind: JournalKind, text: String, plan: JournalPlan) throws -> JournalEntry {
        let url = try file(for: entry.day)
        guard entry.kind != .migrated else { throw JournalFileError("已迁移的记录请在目标日期修改。") }
        let line = try checkedLine(text, kind: kind, day: entry.day, entry: entry) + plan.suffix
        guard try folderExists() else { throw JournalFileError.stale }
        return try coordinated(url, .write) {
            let content = try read(url)
            guard let revised = JournalMarkdown.replacing(entry, in: content, with: line),
                  let updated = JournalMarkdown.entries(in: revised, day: entry.day).first(where: { $0.id == entry.id }),
                  updated.kind == kind, updated.source == entry.source, updated.plan == plan,
                  updated.linkedDay == entry.linkedDay, updated.transferID == entry.transferID
            else { throw JournalFileError.stale }
            try write(revised, to: url, replacing: content)
            return updated
        }
    }

    public func migrate(_ entry: JournalEntry, to day: String) throws {
        _ = try migrateWithUndo(entry, to: day)
    }

    public func migrateWithUndo(_ entry: JournalEntry, to day: String) throws -> JournalMoveReceipt {
        let source = try file(for: entry.day)
        let target = try file(for: day)
        guard entry.kind == .task else { throw JournalFileError("只能迁移未完成的任务。") }
        guard day != entry.day else { throw JournalFileError("请选择与原日期不同的日期。") }
        guard try folderExists() else { throw JournalFileError.stale }

        return try coordinated(source, .transfer(target)) {
            let original = try read(source)
            let token = try transferID(for: entry, to: day, in: original)
            let marker = JournalMarkdown.migrating(entry, to: day, transferID: token)
            guard let revised = JournalMarkdown.replacing(entry, in: original, with: marker) else {
                throw JournalFileError.stale
            }

            // Commit the destination first. A retry after an interrupted source write
            // must leave the destination (including any subsequent edits) untouched.
            let contents = try read(target)
            let entries = JournalMarkdown.entries(in: contents, day: day)
            let destination: JournalEntry
            let targetAfter: String
            let targetBefore: String?
            if let existing = entries.first(where: { $0.transferID == token && $0.linkedDay == entry.day }) {
                destination = existing
                targetAfter = contents
                // A previous attempt committed this task. It may have been edited since.
                targetBefore = nil
            } else {
                let plan = entry.plan.moved(from: entry.day, to: day)
                let line = JournalMarkdown.line(kind: .task, text: entry.text, linkedDay: entry.day,
                                                transferID: token, source: entry.source) + plan.suffix
                (targetAfter, destination) = try appending(line, day: day, to: contents)
                guard destination.plan == plan, destination.source == entry.source,
                      destination.transferID == token else { throw JournalFileError.stale }
                targetBefore = contents
                try write(targetAfter, to: target, replacing: contents)
            }
            do {
                try write(revised, to: source, replacing: original)
            } catch {
                throw JournalFileError("任务已写入 \(day)，原日期标记失败。请刷新后重试迁移到同一天。")
            }
            return JournalMoveReceipt(original: entry, destination: destination, root: root,
                                      sourceBefore: original, sourceAfter: revised,
                                      targetBefore: targetBefore, targetAfter: targetAfter)
        }
    }

    public func undoMove(_ receipt: JournalMoveReceipt) throws {
        guard root == receipt.root else { throw JournalFileError.invalidPath }
        guard let targetBefore = receipt.targetBefore else { throw JournalUndoConflict.preexisting }
        guard try folderExists() else { throw JournalUndoConflict.changed }
        let source = try file(for: receipt.original.day)
        let target = try file(for: receipt.destination.day)
        try coordinated(source, .transfer(target)) {
            guard try readData(source).elementsEqual(receipt.sourceAfter.utf8),
                  try readData(target).elementsEqual(receipt.targetAfter.utf8) else {
                throw JournalUndoConflict.changed
            }
            // Restore the live task before removing its copy. Never delete the day file.
            try write(receipt.sourceBefore, to: source, replacing: receipt.sourceAfter)
            do {
                try write(targetBefore, to: target, replacing: receipt.targetAfter)
            } catch {
                // Roll back only while both copies are still exactly as expected.
                do {
                    guard try read(target).utf8.elementsEqual(receipt.targetAfter.utf8) else {
                        throw JournalFileError.stale
                    }
                    try write(receipt.sourceAfter, to: source, replacing: receipt.sourceBefore)
                } catch {
                    throw JournalFileError("撤销未全部完成，请核对 \(receipt.original.day) 和 \(receipt.destination.day) 的任务。")
                }
                throw JournalFileError("目标日记暂时无法写入，已保留迁移状态。请稍后重试。")
            }
        }
    }

    // Once a task has moved, its incoming transfer ID survives renames and step edits.
    // Before the first move, use its source anchor or the original Markdown line.
    // Only indistinguishable rows need an ordinal to make interrupted writes retryable.
    private func transferID(for entry: JournalEntry, to day: String, in original: String) throws -> String {
        let entries = JournalMarkdown.entries(in: original, day: entry.day)
        let claimed = Set(entries.filter { $0.kind == .migrated }.compactMap(\.transferID))
        func origin(_ item: JournalEntry) -> String {
            if let id = item.transferID { return "transfer:\(id)" }
            if let source = item.source { return "source:\(source.filename)|\(source.location)" }
            return "line:\(item.rawLine)"
        }
        let anchor = origin(entry)
        let key = "\(entry.day)|\(day)|\(anchor)"
        let digest = SHA256.hash(data: Data(key.precomposedStringWithCanonicalMapping.utf8))
        let prefix = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        var slot = 0
        for item in entries where item.kind == .task && origin(item) == anchor {
            while claimed.contains("\(prefix).\(slot)") { slot += 1 }
            if item.lineIndex == entry.lineIndex { return "\(prefix).\(slot)" }
            slot += 1
        }
        throw JournalFileError.stale
    }

    private func checkedLine(_ text: String, kind: JournalKind, day: String, entry: JournalEntry? = nil) throws -> String {
        guard kind != .migrated else { throw JournalFileError("请通过迁移操作选择目标日期。") }
        let value = text.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.rangeOfCharacter(from: .newlines) == nil else {
            throw JournalFileError("请输入一条非空的单行记录。")
        }
        let line = JournalMarkdown.line(kind: kind, text: value)
        guard !JournalMarkdown.entries(in: line, day: day).isEmpty else {
            throw JournalFileError("记录中有未闭合的注释，请检查内容。")
        }
        guard let entry else { return line }
        return JournalMarkdown.line(
            kind: kind, text: value, linkedDay: entry.linkedDay, transferID: entry.transferID, source: entry.source
        )
    }

    private func file(for day: String) throws -> URL {
        guard JournalMarkdown.isValidDay(day) else { throw JournalFileError("日期无效，请重新选择日期。") }
        return folder.appendingPathComponent("\(day).md", isDirectory: false)
    }

    // attributesOfItem inspects the link itself, including dangling symlinks.
    private func itemType(_ url: URL) throws -> FileAttributeType? {
        do {
            let attributes = try files.attributesOfItem(atPath: url.path)
            guard let type = attributes[.type] as? FileAttributeType else { throw JournalFileError.invalidPath }
            return type
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func folderExists() throws -> Bool {
        guard root.isFileURL, try itemType(root) == .typeDirectory else { throw JournalFileError.invalidPath }
        guard let type = try itemType(folder) else { return false }
        guard type == .typeDirectory else { throw JournalFileError.invalidPath }
        return true
    }

    private func readData(_ url: URL, localOnly: Bool = false) throws -> Data {
        guard try folderExists() else { throw JournalFileError.invalidPath }
        guard let type = try itemType(url) else {
            if localOnly { return Data() }
            let placeholder = folder.appendingPathComponent(".\(url.lastPathComponent).icloud", isDirectory: false)
            if let placeholderType = try itemType(placeholder) {
                guard placeholderType == .typeRegular else { throw JournalFileError.invalidPath }
                try? files.startDownloadingUbiquitousItem(at: placeholder)
                throw JournalFileError("「\(url.lastPathComponent)」尚未从 iCloud 下载，请稍后重试。")
            }
            return Data()
        }
        guard type == .typeRegular else { throw JournalFileError.invalidPath }
        if localOnly {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return Data() }
            let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            guard values.ubiquitousItemDownloadingStatus != .notDownloaded else { return Data() }
        }
        return try Data(contentsOf: url)
    }

    private func read(_ url: URL, localOnly: Bool = false) throws -> String {
        let data = try readData(url, localOnly: localOnly)
        // Keep an existing UTF-8 BOM and reject lossy decoding before any edit.
        let content = String(decoding: data, as: UTF8.self)
        guard data.elementsEqual(content.utf8) else {
            throw JournalFileError("「\(url.lastPathComponent)」无法按 UTF-8 读取，原文件已保留。")
        }
        return content
    }

    private func appending(_ line: String, day: String, to content: String) throws -> (String, JournalEntry) {
        let revised = JournalMarkdown.appending(line, to: content, day: day)
        guard revised != content, let entry = JournalMarkdown.entries(in: revised, day: day).last,
              entry.rawLine.utf8.elementsEqual(line.utf8) else {
            throw JournalFileError("无法追加记录，请检查 \(day) 中是否有未闭合的代码块或注释。")
        }
        return (revised, entry)
    }

    private func write(_ revised: String, to url: URL, replacing original: String) throws {
        // Also catch changes made by editors that do not use file coordination.
        guard try read(url).utf8.elementsEqual(original.utf8) else { throw JournalFileError.stale }
        try Data(revised.utf8).write(to: url, options: .atomic)
    }

    private enum Access {
        case read, metadata, write, transfer(URL)
    }

    private func coordinated<T>(_ url: URL, _ access: Access, _ work: () throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        var result: Result<T, Error>?
        func perform(_ first: URL, _ second: URL? = nil) {
            result = Result {
                // Never follow a coordinated rename into a different day or notebook.
                guard first.standardizedFileURL.path == url.standardizedFileURL.path else {
                    throw JournalFileError.invalidPath
                }
                if case .transfer(let target) = access, second?.standardizedFileURL.path != target.standardizedFileURL.path {
                    throw JournalFileError.invalidPath
                }
                return try work()
            }
        }
        switch access {
        case .read:
            coordinator.coordinate(readingItemAt: url, options: [], error: &error) { perform($0) }
        case .metadata:
            coordinator.coordinate(readingItemAt: url, options: .immediatelyAvailableMetadataOnly, error: &error) {
                perform($0)
            }
        case .write:
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &error) { perform($0) }
        case .transfer(let target):
            coordinator.coordinate(
                writingItemAt: url, options: .forMerging,
                writingItemAt: target, options: .forMerging, error: &error
            ) { perform($0, $1) }
        }
        if let error { throw error }
        guard let result else { throw JournalFileError("无法访问子弹笔记，请稍后重试。") }
        return try result.get()
    }
}
