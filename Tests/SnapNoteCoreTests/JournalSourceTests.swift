import XCTest
@testable import SnapNoteCore

final class JournalSourceTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapNote-Source-\(UUID().uuidString)", isDirectory: true)
    private var folder: URL { root.appendingPathComponent("子弹笔记", isDirectory: true) }
    private let today = "2026-12-14"
    private let tomorrow = "2026-12-15"
    private let source = JournalSource(filename: "会议.md", quote: "约小王\r\n对齐时间", location: 2, title: "会议 --> 备注")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func url(_ day: String) -> URL { folder.appendingPathComponent("\(day).md") }

    private func expectFailure(
        file: StaticString = #filePath, line: UInt = #line, _ action: () async throws -> Void
    ) async {
        do {
            try await action()
            XCTFail("Expected the operation to fail", file: file, line: line)
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty, file: file, line: line)
        }
    }

    func testRangeUsesUTF16AndOnlyAcceptsUnambiguousDrift() {
        let expected = NSRange(location: 2, length: source.quote.utf16.count)
        XCTAssertEqual(source.range(in: "🐳" + source.quote + " " + source.quote), expected)
        XCTAssertEqual(source.range(in: "前言🐳" + source.quote), NSRange(location: 4, length: expected.length))
        XCTAssertNil(source.range(in: source.quote + " " + source.quote))
        XCTAssertNil(source.range(in: "已改成其他文字"))
        let overlap = JournalSource(filename: "a.md", quote: "aa", location: 8, title: "")
        XCTAssertNil(overlap.range(in: "aaa"))
        XCTAssertEqual(overlap.range(in: "aa"), NSRange(location: 0, length: 2))
    }

    func testInvalidMetadataNeverBecomesAFileReference() async throws {
        let files = JournalFiles(root: root)
        for name in ["../外部.md", "/tmp/外部.md", "..", "子目录\\外部.md", "x:y.md", "a\0b.md", ""] {
            let invalid = JournalSource(filename: name, quote: "选择", location: 0, title: "")
            await expectFailure { _ = try await files.capture(invalid, on: today) }
            await expectFailure { _ = try await files.linkedEntries(filename: name) }
            let token = try JSONEncoder().encode(invalid).base64EncodedString()
            let raw = "- [ ] 保留 <!-- snapnote-source:\(token) -->"
            XCTAssertNil(JournalMarkdown.entries(in: raw, day: today).first?.source)
        }
        for location in [-1, NSNotFound] {
            let invalid = JournalSource(filename: source.filename, quote: "原文", location: location, title: "")
            await expectFailure { _ = try await files.capture(invalid, on: today) }
            XCTAssertNil(invalid.range(in: "原文"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testCaptureTracksTheOriginalSelectionThroughEditsCompletionAndMoves() async throws {
        let files = JournalFiles(root: root)
        let ordinary = root.appendingPathComponent(source.filename)
        let body = Data(("🐳" + source.quote + "\n正文").utf8)
        try body.write(to: ordinary)
        let initial = try await files.capture(source, on: today)
        XCTAssertEqual(initial.text, "约小王 对齐时间")
        XCTAssertEqual(initial.source, source)
        XCTAssertFalse(initial.rawLine.contains(source.title))
        let edited = try await files.change(initial, to: .task, text: "已约，待确认")
        XCTAssertEqual(edited.source, source)
        let receipt = try await files.migrateWithUndo(edited, to: tomorrow)
        XCTAssertEqual(receipt.original, edited)
        XCTAssertEqual(receipt.destination.source, source)
        let oldDay = try await files.load(today)
        XCTAssertEqual(JournalMarkdown.entries(in: oldDay, day: today).first?.source, source)
        let duplicate = try await JournalFiles(root: root).capture(source, on: today)
        XCTAssertEqual(duplicate, receipt.destination)
        let done = try await files.change(duplicate, to: .done, text: "确认完成")
        let again = try await files.capture(source, on: today)
        XCTAssertEqual(again, done)
        let links = try await files.linkedEntries(filename: source.filename)
        XCTAssertEqual(links, [done])
        let cancelled = try await files.change(done, to: .cancelled, text: done.text)
        let visible = try await files.availableLinks(filename: source.filename)
        XCTAssertEqual(visible, [cancelled])
        XCTAssertEqual(try Data(contentsOf: ordinary), body)
    }

    func testSameQuoteAtDifferentOffsetsIsDistinctAndAChangedTitleDoesNotDuplicate() async throws {
        let files = JournalFiles(root: root)
        let first = try await files.capture(source, on: today)
        let renamed = JournalSource(filename: source.filename, quote: source.quote, location: 2, title: "新标题")
        let existing = try await files.capture(renamed, on: tomorrow)
        XCTAssertEqual(existing, first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(tomorrow).path))
        let nextSource = JournalSource(filename: source.filename, quote: source.quote, location: 92, title: "新标题")
        let next = try await files.capture(nextSource, on: today)
        let links = try await files.linkedEntries(filename: source.filename)
        XCTAssertEqual(links, [first, next])
    }

    func testCaptureResolvesShiftedSelectionAgainstCurrentTextWithoutUsingCachedLinks() async throws {
        let files = JournalFiles(root: root)
        let first = try await files.capture(source, on: today, sourceText: "🐳" + source.quote)
        let moved = try await files.migrateWithUndo(first, to: tomorrow)
        let shifted = JournalSource(filename: source.filename, quote: source.quote, location: 4, title: "新标题")
        let snapshot = "前言🐳" + source.quote
        let repeated = try await JournalFiles(root: root).capture(shifted, on: today, sourceText: snapshot)
        XCTAssertEqual(repeated, moved.destination)
        let links = try await files.linkedEntries(filename: source.filename)
        XCTAssertEqual(links, [moved.destination])
    }

    func testCaptureDoesNotMergeSeparateIdenticalSelectionsOrAcceptAmbiguousDrift() async throws {
        let files = JournalFiles(root: root)
        let prefix = "🐳" + source.quote + "\n"
        let text = prefix + source.quote
        let second = JournalSource(filename: source.filename, quote: source.quote,
                                   location: prefix.utf16.count, title: source.title)
        let a = try await files.capture(source, on: today, sourceText: text)
        let b = try await files.capture(second, on: today, sourceText: text)
        XCTAssertNotEqual(a.id, b.id)
        let repeated = try await files.capture(second, on: tomorrow, sourceText: text)
        XCTAssertEqual(repeated, b)
        await expectFailure { _ = try await files.capture(source, on: tomorrow, sourceText: "新前言" + text) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(tomorrow).path))
    }

    func testSimultaneousCrossDayCapturesHaveOneResult() async throws {
        let first = JournalFiles(root: root)
        let second = JournalFiles(root: root)
        let selection = source
        let dayA = today, dayB = tomorrow
        async let thisDay = first.capture(selection, on: dayA)
        async let nextDay = second.capture(selection, on: dayB)
        let pair = try await (thisDay, nextDay)
        XCTAssertEqual(pair.0, pair.1)
        let links = try await first.linkedEntries(filename: source.filename)
        XCTAssertEqual(links, [pair.0])
    }

    func testPassiveLinksSkipDamagedDaysPlaceholdersAndLinksWhileCaptureRequiresReliableLookup() async throws {
        let files = JournalFiles(root: root)
        let task = try await files.capture(source, on: today)
        let placeholder = folder.appendingPathComponent(".2026-12-12.md.icloud")
        try Data().write(to: placeholder)
        try Data([0xff, 0xff]).write(to: url(tomorrow))
        try FileManager.default.createSymbolicLink(at: url("2026-12-13"), withDestinationURL: url(today))
        let visible = try await files.availableLinks(filename: source.filename)
        XCTAssertEqual(visible, [task])
        let other = JournalSource(filename: "另一份.md", quote: "未知", location: 0, title: "")
        await expectFailure { _ = try await files.capture(other, on: today) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("2026-12-12").path))
        let current = try await files.load(today)
        XCTAssertEqual(JournalMarkdown.entries(in: current, day: today), [task])
    }

    func testUndoRestoresBothFilesByteForByteAndDoesNotDeleteAnInitiallyMissingDay() async throws {
        let files = JournalFiles(root: root)
        let task = try await files.capture(source, on: today)
        let before = try Data(contentsOf: url(today))
        let receipt = try await files.migrateWithUndo(task, to: tomorrow)
        try await files.undoMove(receipt)
        XCTAssertEqual(try Data(contentsOf: url(today)), before)
        XCTAssertEqual(try Data(contentsOf: url(tomorrow)), Data())
        await expectFailure { try await files.undoMove(receipt) }
        let existing = Data("# 周二\r\n\r\n正文无尾换行".utf8)
        try existing.write(to: url(tomorrow), options: .atomic)
        let again = try await files.migrateWithUndo(task, to: tomorrow)
        try await JournalFiles(root: root).undoMove(again)
        let links = try await files.linkedEntries(filename: source.filename)
        XCTAssertEqual(links, [task])
        XCTAssertEqual(try Data(contentsOf: url(tomorrow)), existing)
    }

    func testUndoRejectsChangesToEitherFileOrNotebookBeforeAnyWrite() async throws {
        let files = JournalFiles(root: root)
        let task = try await files.capture(source, on: today)
        let receipt = try await files.migrateWithUndo(task, to: tomorrow)
        let moved = try Data(contentsOf: url(today))
        let target = try Data(contentsOf: url(tomorrow))
        let other = root.appendingPathComponent("副本")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: folder, to: other.appendingPathComponent("子弹笔记"))
        await expectFailure { try await JournalFiles(root: other).undoMove(receipt) }
        for day in [today, tomorrow] {
            try moved.write(to: url(today), options: .atomic)
            try target.write(to: url(tomorrow), options: .atomic)
            let external = try Data(contentsOf: url(day)) + Data("外部改动".utf8)
            try external.write(to: url(day), options: .atomic)
            do {
                try await files.undoMove(receipt)
                XCTFail("Mutated journals must invalidate the receipt")
            } catch JournalUndoConflict.changed {}
            XCTAssertEqual(try Data(contentsOf: url(today)), day == today ? external : moved)
            XCTAssertEqual(try Data(contentsOf: url(tomorrow)), day == tomorrow ? external : target)
        }
    }

    func testUndoAfterAnInterruptedMoveRejectsThePreexistingTargetPermanently() async throws {
        let files = JournalFiles(root: root)
        let task = try await files.capture(source, on: today)
        let before = try Data(contentsOf: url(today))
        try await files.migrate(task, to: tomorrow)
        let destination = try Data(contentsOf: url(tomorrow))
        try before.write(to: url(today), options: .atomic)
        let retry = try await files.migrateWithUndo(task, to: tomorrow)
        do {
            try await files.undoMove(retry)
            XCTFail("Undo must not remove a previous attempt's destination")
        } catch JournalUndoConflict.preexisting {}
        XCTAssertEqual(try Data(contentsOf: url(tomorrow)), destination)
        let links = try await files.linkedEntries(filename: source.filename)
        XCTAssertEqual(links, [retry.destination])
    }

    func testUndoRollsBackTheSourceWhenTheDestinationCannotBeWritten() async throws {
        let files = JournalFiles(root: root)
        let task = try await files.capture(source, on: today)
        let receipt = try await files.migrateWithUndo(task, to: tomorrow)
        let moved = try Data(contentsOf: url(today))
        let target = try Data(contentsOf: url(tomorrow))
        let path = url(tomorrow).path
        do {
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        } catch {
            throw XCTSkip("The temporary filesystem does not support locking files.")
        }
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        do {
            try await files.undoMove(receipt)
            XCTFail("The locked target should prevent undo")
        } catch {
            XCTAssertFalse(error is JournalUndoConflict, "A transient write error must remain retryable")
        }
        XCTAssertEqual(try Data(contentsOf: url(today)), moved)
        XCTAssertEqual(try Data(contentsOf: url(tomorrow)), target)
    }
}
