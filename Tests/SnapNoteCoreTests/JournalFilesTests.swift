import XCTest
@testable import SnapNoteCore

final class JournalFilesTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapNote-Journal-\(UUID().uuidString)", isDirectory: true)
    private var folder: URL { root.appendingPathComponent("子弹笔记", isDirectory: true) }
    private let today = "2026-12-14"
    private let yesterday = "2026-12-13"
    private let tomorrow = "2026-12-15"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func url(_ day: String) -> URL { folder.appendingPathComponent("\(day).md") }

    private func entries(_ day: String) throws -> [JournalEntry] {
        JournalMarkdown.entries(in: try String(contentsOf: url(day), encoding: .utf8), day: day)
    }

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

    func testReadAndInvalidWritesHaveNoSideEffects() async throws {
        let journal = JournalFiles(root: root)
        let content = try await journal.load(today)
        let days = try await journal.days()
        XCTAssertEqual(content, "")
        XCTAssertEqual(days, [])
        for text in ["  \t ", "a\nb", "a\rb", "a\u{2028}b", "<!--"] {
            await expectFailure { try await journal.append(text, kind: .task, to: today) }
        }
        for day in ["../2026-12-14", "2026-02-29"] {
            await expectFailure { try await journal.append("访谈", kind: .event, to: day) }
            await expectFailure { _ = try await journal.load(day) }
        }
        await expectFailure { try await journal.append("不能伪造迁移", kind: .migrated, to: today) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testOnlyRealJournalDaysAreListedAndNotebookRootsStaySeparate() async throws {
        let other = root.appendingPathComponent("另一份便签", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let journal = JournalFiles(root: root)
        let second = JournalFiles(root: other)
        let ordinary = root.appendingPathComponent("\(today).md")
        try "普通便签".write(to: ordinary, atomically: true, encoding: .utf8)
        try await journal.append("  在这里  ", kind: .event, to: today)
        try await journal.append("回顾", kind: .note, to: yesterday)
        try await second.append("另一目录", kind: .task, to: today)
        try Data().write(to: url("2026-02-30"))
        try Data().write(to: folder.appendingPathComponent("普通.md"))
        try FileManager.default.createDirectory(at: url(tomorrow), withIntermediateDirectories: false)
        let days = try await journal.days()
        let otherDays = try await second.days()
        XCTAssertEqual(days, [today, yesterday])
        XCTAssertEqual(otherDays, [today])
        XCTAssertEqual(try entries(today).map(\.text), ["在这里"])
        XCTAssertEqual(try String(contentsOf: ordinary, encoding: .utf8), "普通便签")
        await expectFailure { try await journal.append("覆盖目录", kind: .task, to: tomorrow) }
    }

    func testChangePreservesSurroundingMarkdownAndRefusesStaleEditsAndMigration() async throws {
        let journal = JournalFiles(root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let prefix = "\u{FEFF}---\r\n作者: 张三\r\n---\r\n# 自定义\r\n  "
        let suffix = "\r\n\r\n正文 **保留**"
        let original = prefix + "- [ ] 报销" + suffix
        try Data(original.utf8).write(to: url(today), options: .atomic)
        let task = try XCTUnwrap(entries(today).first)
        try await journal.append("下雨", kind: .note, to: today)
        try await journal.change(task, to: .done, text: " 已报销 ")
        let expected = prefix + "- [x] 已报销" + suffix + "\r\n- — 下雨\r\n"
        XCTAssertEqual(try Data(contentsOf: url(today)), Data(expected.utf8))
        await expectFailure { try await journal.change(task, to: .cancelled, text: task.text) }
        await expectFailure { try await journal.migrate(task, to: tomorrow) }
        let done = try XCTUnwrap(entries(today).first)
        await expectFailure { try await journal.migrate(done, to: tomorrow) }
        await expectFailure { try await journal.change(done, to: .task, text: "一\n二") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(tomorrow).path))
        XCTAssertEqual(try Data(contentsOf: url(today)), Data(expected.utf8))
    }

    func testMigrationWorksInBothDirectionsAndKeepsLinksAcrossEdits() async throws {
        let journal = JournalFiles(root: root)
        try await journal.append("整理清单", kind: .task, to: today)
        let task = try XCTUnwrap(entries(today).first)
        await expectFailure { try await journal.migrate(task, to: today) }
        try await journal.migrate(task, to: yesterday)
        let source = try XCTUnwrap(entries(today).first)
        let target = try XCTUnwrap(entries(yesterday).first)
        XCTAssertEqual(source.kind, .migrated)
        XCTAssertEqual(source.linkedDay, yesterday)
        XCTAssertEqual(target.kind, .task)
        XCTAssertEqual(target.linkedDay, today)
        XCTAssertEqual(try XCTUnwrap(source.transferID), target.transferID)
        await expectFailure { try await journal.change(source, to: .task, text: source.text) }

        await expectFailure { try await journal.change(target, to: .task, text: "<!-- 隐藏") }
        try await journal.change(target, to: .task, text: "核对清单")
        let edited = try XCTUnwrap(entries(yesterday).first)
        XCTAssertEqual(edited.transferID, target.transferID)
        try await journal.migrate(edited, to: tomorrow)
        let middle = try XCTUnwrap(entries(yesterday).first)
        XCTAssertTrue(middle.rawLine.contains("← [[\(today)]] → [[\(tomorrow)]]"))
        XCTAssertEqual(try entries(tomorrow).first?.text, "核对清单")
        XCTAssertEqual(try entries(tomorrow).first?.linkedDay, yesterday)
    }

    func testRetryAfterInterruptedMigrationPreservesEditedTargetAndDistinctDuplicateTasks() async throws {
        let journal = JournalFiles(root: root)
        for _ in 0..<2 { try await journal.append("喝水", kind: .task, to: today) }
        let before = try Data(contentsOf: url(today))
        let tasks = try entries(today)
        let first = try XCTUnwrap(tasks.first)
        let second = try XCTUnwrap(tasks.last)
        try await journal.migrate(first, to: tomorrow)
        let target = try XCTUnwrap(entries(tomorrow).first)
        // Reproduce the exact state after the destination commits and the source write fails.
        try before.write(to: url(today), options: .atomic)
        try await journal.change(target, to: .done, text: "喝温水")
        let committed = try Data(contentsOf: url(tomorrow))
        let restarted = JournalFiles(root: root)
        try await restarted.migrate(first, to: tomorrow)
        XCTAssertEqual(try Data(contentsOf: url(tomorrow)), committed)
        XCTAssertEqual(try entries(today).first?.transferID, target.transferID)
        try await restarted.migrate(second, to: tomorrow)
        XCTAssertEqual(try entries(tomorrow).map(\.text), ["喝温水", "喝水"])
        XCTAssertEqual(try Set(entries(tomorrow).compactMap(\.transferID)).count, 2)
    }

    func testRetryAfterSourceLineShiftsReusesTheEditedDestination() async throws {
        let journal = JournalFiles(root: root)
        try await journal.append("预约体检", kind: .task, to: today)
        let before = try await journal.load(today)
        let first = try XCTUnwrap(entries(today).first)
        try await journal.migrate(first, to: tomorrow)
        let target = try XCTUnwrap(entries(tomorrow).first)
        try await journal.change(target, to: .done, text: "预约年度体检")
        let committed = try Data(contentsOf: url(tomorrow))

        // The first write succeeded, then another editor added lines above the original task.
        try Data(("# 外部标题\n- [ ] 另一项\n" + before).utf8).write(to: url(today), options: .atomic)
        let shifted = try XCTUnwrap(entries(today).last)
        XCTAssertNotEqual(shifted.lineIndex, first.lineIndex)
        try await JournalFiles(root: root).migrate(shifted, to: tomorrow)
        XCTAssertEqual(try Data(contentsOf: url(tomorrow)), committed)
        XCTAssertEqual(try entries(today).last?.transferID, target.transferID)
        XCTAssertEqual(try entries(today).first?.kind, .task)
    }

    func testNewIdenticalTaskCanReuseTheOriginalLineNumber() async throws {
        let journal = JournalFiles(root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let line = "- [ ] 喝水\n"
        try Data(line.utf8).write(to: url(today))
        let first = try XCTUnwrap(entries(today).first)
        try await journal.migrate(first, to: tomorrow)
        let marked = try await journal.load(today)
        try Data((line + marked).utf8).write(to: url(today), options: .atomic)
        let next = try XCTUnwrap(entries(today).first)
        XCTAssertEqual(next.lineIndex, first.lineIndex)
        try await JournalFiles(root: root).migrate(next, to: tomorrow)
        let tokens = try Set(entries(tomorrow).compactMap(\.transferID))
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(tokens, try Set(entries(today).compactMap(\.transferID)))
    }

    func testCloudPlaceholdersAppearOnceAndReportAnUnreadableDay() async throws {
        let journal = JournalFiles(root: root)
        try await journal.append("已下载", kind: .note, to: today)
        for name in [".\(yesterday).md.icloud", ".\(today).md.icloud", ".2026-02-30.md.icloud",
                     "\(tomorrow).md.icloud", ".\(tomorrow).txt.icloud"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let days = try await journal.days()
        XCTAssertEqual(days, [today, yesterday])
        await expectFailure { _ = try await journal.load(yesterday) }
        let content = try await journal.load(today)
        XCTAssertTrue(content.contains("已下载"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(yesterday).path))
    }

    func testUnreadableOrUnappendableTargetLeavesBothFilesUntouched() async throws {
        let journal = JournalFiles(root: root)
        try await journal.append("提交申请", kind: .task, to: today)
        let task = try XCTUnwrap(entries(today).first)
        let original = try Data(contentsOf: url(today))
        for data in [Data([0xff, 0x80]), Data("~~~swift\n".utf8)] {
            try data.write(to: url(tomorrow), options: .atomic)
            await expectFailure { try await journal.append("新内容", kind: .note, to: tomorrow) }
            await expectFailure { try await journal.migrate(task, to: tomorrow) }
            XCTAssertEqual(try Data(contentsOf: url(tomorrow)), data)
            XCTAssertEqual(try Data(contentsOf: url(today)), original)
        }
        let placeholder = folder.appendingPathComponent(".\(yesterday).md.icloud")
        try Data().write(to: placeholder)
        await expectFailure { try await journal.append("新内容", kind: .task, to: yesterday) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(yesterday).path))
    }

    func testRejectsSymbolicLinksAtEveryLevel() async throws {
        let journal = JournalFiles(root: root)
        let other = root.appendingPathComponent("其他", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: other.appendingPathComponent("子弹笔记"), withDestinationURL: root)
        let alias = root.appendingPathComponent("别名", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        for location in [other, alias] {
            await expectFailure { try await JournalFiles(root: location).append("错误路径", kind: .task, to: today) }
        }
        let outside = root.appendingPathComponent("\(today).md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: url(today), withDestinationURL: outside)
        await expectFailure { try await journal.append("悬空链接", kind: .task, to: today) }
        try "普通便签".write(to: outside, atomically: true, encoding: .utf8)
        await expectFailure { _ = try await journal.load(today) }
        await expectFailure { try await journal.append("篡改", kind: .task, to: today) }
        let days = try await journal.days()
        XCTAssertEqual(days, [])
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "普通便签")
    }

    func testConcurrentAppendsAcrossInstancesAreSerialized() async throws {
        let journals = [JournalFiles(root: root), JournalFiles(root: root)]
        let day = today
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<12 {
                group.addTask {
                    try await journals[number % 2].append("任务\(number)", kind: .task, to: day)
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(try Set(entries(day).map(\.text)), Set((0..<12).map { "任务\($0)" }))
    }
}
