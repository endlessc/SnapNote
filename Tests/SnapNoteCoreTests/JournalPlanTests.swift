import XCTest
@testable import SnapNoteCore

final class JournalPlanTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapNote-Plan-\(UUID().uuidString)", isDirectory: true)
    private let start = "2026-12-30"
    private let first = "2026-12-31"
    private let second = "2027-01-02"
    private let third = "2027-01-08"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func entries(_ day: String) async throws -> [JournalEntry] {
        let content = try await JournalFiles(root: root).load(day)
        return JournalMarkdown.entries(in: content, day: day)
    }

    private func movedTwice(_ files: JournalFiles) async throws -> JournalEntry {
        let source = JournalSource(filename: "会议.md", quote: "准备材料", location: 0, title: "会议")
        let task = try await files.capture(source, on: start)
        XCTAssertEqual(task.deferrals, 0)
        let once = try await files.migrateWithUndo(task, to: first).destination
        XCTAssertEqual(once.deferrals, 1)
        XCTAssertFalse(once.isStepSuggested)
        XCTAssertFalse(once.rawLine.contains("snapnote-plan:"))
        let renamed = try await files.change(once, to: .task, text: "准备会议材料")
        let twice = try await files.migrateWithUndo(renamed, to: second).destination
        XCTAssertEqual(twice.deferrals, 2)
        XCTAssertTrue(twice.isStepSuggested)
        XCTAssertEqual(twice.source, source)
        return twice
    }

    func testStepIsOneReadableTaskAndIndependentOfParentCompletion() async throws {
        let files = JournalFiles(root: root)
        let task = try await movedTwice(files)
        let planned = try await files.updateStep(task, text: "  建大纲  ")
        XCTAssertFalse(planned.isStepSuggested)
        XCTAssertEqual(planned.step, "建大纲")
        XCTAssertTrue(planned.rawLine.contains(" · 下一步：建大纲"))
        XCTAssertEqual(planned.transferID, task.transferID)
        XCTAssertEqual(planned.linkedDay, first)
        let completed = try await files.updateStep(planned, text: "联系小王 · 下一步：建大纲", done: true)
        let reloaded = try await entries(second)
        XCTAssertEqual(reloaded, [completed])
        XCTAssertTrue(completed.stepDone)
        XCTAssertEqual(completed.step, "联系小王 · 下一步：建大纲")
        XCTAssertEqual(completed.kind, .task)
        XCTAssertEqual(completed.text, task.text)
        XCTAssertEqual(JournalProgress(entries: reloaded).pending, 1)
        XCTAssertEqual(JournalProgress(entries: reloaded).done, 0)

        let done = try await files.change(completed, to: .done, text: "会议材料")
        let restored = try await files.change(done, to: .task, text: done.text)
        XCTAssertEqual(restored.step, completed.step)
        XCTAssertTrue(restored.stepDone)
        XCTAssertFalse(restored.isStepSuggested)
        let receipt = try await files.migrateWithUndo(restored, to: third)
        XCTAssertEqual(receipt.destination.deferrals, 3)
        XCTAssertEqual(receipt.destination.step, completed.step)
        XCTAssertTrue(receipt.destination.stepDone)
        XCTAssertEqual(receipt.destination.source, task.source)
        let moved = try await entries(second)
        XCTAssertEqual(moved.first?.kind, .migrated)
        XCTAssertEqual(moved.first?.step, completed.step)
        try await files.undoMove(receipt)
        let afterUndo = try await entries(second)
        XCTAssertEqual(afterUndo, [restored])
    }

    func testEarlierMoveRestartsTheStreakButDoesNotUndoASkip() async throws {
        let files = JournalFiles(root: root)
        let task = try await movedTwice(files)
        let earlier = try await files.migrateWithUndo(task, to: first).destination
        XCTAssertEqual(earlier.deferrals, 0)
        XCTAssertFalse(earlier.isStepSuggested)
        let once = try await files.migrateWithUndo(earlier, to: second).destination
        XCTAssertEqual(once.deferrals, 1)
        XCTAssertFalse(once.isStepSuggested)
        let twice = try await files.migrateWithUndo(once, to: third).destination
        XCTAssertTrue(twice.isStepSuggested)
        let skipped = try await files.updateStep(twice, text: nil)
        XCTAssertNil(skipped.step)
        XCTAssertFalse(skipped.isStepSuggested)
        let back = try await JournalFiles(root: root).migrateWithUndo(skipped, to: start).destination
        let next = try await files.migrateWithUndo(back, to: first).destination
        let later = try await files.migrateWithUndo(next, to: second).destination
        XCTAssertEqual(later.deferrals, 2)
        XCTAssertFalse(later.isStepSuggested)
        XCTAssertNil(later.step)
    }

    func testEqualTitlesNeverShareAnAnswerOrStreak() async throws {
        let files = JournalFiles(root: root)
        let twice = try await movedTwice(files)
        try await files.append(twice.text, kind: .task, to: second)
        let original = try await entries(second)
        let namesake = try XCTUnwrap(original.last)
        XCTAssertEqual(namesake.deferrals, 0)
        XCTAssertFalse(namesake.isStepSuggested)
        let withStep = try await files.updateStep(twice, text: "列出议题")
        _ = try await files.migrateWithUndo(namesake, to: third)
        _ = try await files.migrateWithUndo(withStep, to: third)
        let moved = try await entries(third)
        XCTAssertEqual(moved.map(\.text), [twice.text, twice.text])
        XCTAssertEqual(moved.map(\.deferrals), [1, 3])
        XCTAssertEqual(moved.map(\.step), [nil, "列出议题"])
    }

    func testLegacyLinksAndOrdinaryNextStepTextArePreserved() throws {
        let body = "验收 · 下一步：这是原文"
        let past = JournalMarkdown.line(kind: .task, text: body, linkedDay: start, transferID: "old")
        let future = JournalMarkdown.line(kind: .task, text: body, linkedDay: third, transferID: "back")
        let rows = JournalMarkdown.entries(in: past + "\n" + future, day: first)
        XCTAssertEqual(rows.map(\.deferrals), [1, 0])
        XCTAssertEqual(rows.map(\.text), [body, body])
        XCTAssertTrue(rows.allSatisfy { $0.step == nil && !$0.isStepSuggested })
        for suffix in [" <!-- snapnote-plan:2:step -->", " <!-- snapnote-plan:2:unknown -->",
                       " <!-- snapnote-plan:abc:skip -->", " <!-- snapnote-plan:2:done --> · 下一步：普通文字"] {
            let row = try XCTUnwrap(JournalMarkdown.entries(in: "- [ ] " + body + suffix, day: first).first)
            XCTAssertEqual(row.text, body + suffix)
            XCTAssertNil(row.step)
            XCTAssertFalse(row.isStepSuggested)
        }
    }

    func testStaleOrInvalidStepUpdatesLeaveTheWholeDayUnchanged() async throws {
        let files = JournalFiles(root: root)
        let task = try await movedTwice(files)
        let updated = try await files.updateStep(task, text: "联系小王")
        let before = try await files.load(second)
        for (entry, text) in [(task, "旧版本"), (updated, "  "), (updated, "一\n二"), (updated, "<!-- 未闭合")] {
            do {
                try await files.updateStep(entry, text: text)
                XCTFail("A stale or malformed step must never be written")
            } catch {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
        let after = try await files.load(second)
        XCTAssertEqual(Data(after.utf8), Data(before.utf8))
    }
}
