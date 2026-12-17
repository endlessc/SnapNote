import XCTest
@testable import SnapNoteCore

@MainActor
final class FocusWorkflowTests: XCTestCase {
    private var root: URL!
    private var model: JournalSession!
    private let day = "2026-12-14"
    private let source = JournalSource(filename: "周会.md", quote: "发新版给小林", location: 4, title: "周会")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Focus-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let now = try XCTUnwrap(JournalDay.date(day))
        model = JournalSession(clock: { now })
    }

    override func tearDown() async throws {
        model = nil
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func settle() async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while model.isWriting || model.isLoading {
            guard ContinuousClock.now < deadline else {
                XCTFail("Session is still busy")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(6))
        }
    }

    private func captureAndOpen() async throws -> JournalEntry {
        var result: Result<JournalEntry, Error>?
        model.capture(source, in: root) { result = $0 }
        try await settle()
        let entry = try XCTUnwrap(result).get()
        model.showEntry(entry, in: root)
        try await settle()
        XCTAssertEqual(model.requestedEntryID, entry.id)
        model.didRevealEntry()
        return entry
    }

    func testCaptureFocusCompleteReturnAndReopen() async throws {
        let note = root.appendingPathComponent(source.filename)
        let data = Data("# 周会发新版给小林".utf8)
        try data.write(to: note)
        let item = try await captureAndOpen()
        model.text = "手头草稿"
        XCTAssertTrue(model.beginFocus(item))
        model.toggleFocusedTask()
        model.toggleFocusedTask() // duplicate key press while saving
        try await settle()
        XCTAssertEqual(model.focusedEntry?.kind, .done)
        XCTAssertEqual(model.progress.done, 1)
        let files = JournalFiles(root: root)
        let saved = try await files.availableLinks(filename: source.filename)
        XCTAssertEqual(saved, [model.focusedEntry].compactMap { $0 })
        model.toggleFocusedTask()
        try await settle()
        XCTAssertEqual(model.focusedEntry?.kind, .task)
        model.endFocus()
        XCTAssertNil(model.focusedEntry)
        XCTAssertEqual(model.text, "手头草稿")
        let reopened = try await files.capture(source, on: day)
        XCTAssertEqual(reopened, item)
        XCTAssertEqual(try Data(contentsOf: note), data)
    }

    func testMoveChainAndUndoKeepAllDraftsAndSource() async throws {
        var active = try await captureAndOpen()
        for key in ["2026-12-15", "2026-12-18"] {
            model.text = "草稿 " + model.day
            model.move(active, to: key, follow: true)
            try await settle()
            XCTAssertEqual(model.day, key)
            active = try XCTUnwrap(model.entries.first)
            XCTAssertEqual(active.source, source)
            XCTAssertEqual(model.requestedEntryID, active.id)
            model.didRevealEntry()
        }
        for key in ["2026-12-15", day] {
            XCTAssertTrue(model.canUndoMove)
            model.undoLastMove()
            try await settle()
            XCTAssertNil(model.problem)
            XCTAssertEqual(model.day, key)
            XCTAssertEqual(model.text, "草稿 " + key)
            XCTAssertEqual(model.entries.first?.source, source)
        }
        XCTAssertFalse(model.canUndoMove)
        let links = try await JournalFiles(root: root).availableLinks(filename: source.filename)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.day, day)
    }

    func testRefuseDirtyEditAndStaleFocus() async throws {
        let entry = try await captureAndOpen()
        model.beginEditing(entry)
        model.text = "还没写完"
        XCTAssertFalse(model.beginFocus(entry))
        try await settle()
        XCTAssertEqual(model.text, "还没写完")
        model.cancelEditing()
        XCTAssertTrue(model.beginFocus(entry))
        let url = try XCTUnwrap(model.fileURL)
        let external = Data("- [ ] 外部版本\n".utf8)
        try external.write(to: url, options: .atomic)
        model.toggleFocusedTask()
        try await settle()
        XCTAssertNotNil(model.focusProblem)
        XCTAssertEqual(model.focusedEntry, entry)
        XCTAssertEqual(try Data(contentsOf: url), external)
        model.endFocus()
        model.reload()
        try await settle()
        XCTAssertFalse(model.beginFocus(entry))
    }

    func testChangingDirectoryClearsFocusAndUndoHistory() async throws {
        let entry = try await captureAndOpen()
        model.move(entry, to: "2026-12-17", follow: true)
        try await settle()
        let moved = try XCTUnwrap(model.entries.first)
        XCTAssertTrue(model.beginFocus(moved))
        let other = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        model.connect(to: other)
        try await settle()
        XCTAssertNil(model.focusedEntry)
        XCTAssertFalse(model.canUndoMove)
        XCTAssertNil(model.requestedEntryID)
        model.toggleFocusedTask()
        model.undoLastMove()
        XCTAssertFalse(model.isWriting)
        XCTAssertTrue(model.entries.isEmpty)
    }

    func testDirectScheduleDoesNotCreateTodayAndRefusesThePast() async throws {
        let directory = root.appendingPathComponent("子弹笔记")
        var result: Result<JournalEntry, Error>?
        model.capture(source, in: root, on: "2026-12-13") { result = $0 }
        XCTAssertThrowsError(try XCTUnwrap(result).get())
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        model.capture(source, in: root, on: "2026-12-18") { result = $0 }
        try await settle()
        let scheduled = try XCTUnwrap(result).get()
        XCTAssertEqual(scheduled.day, "2026-12-18")
        XCTAssertEqual(scheduled.source, source)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["2026-12-18.md"])
    }

    func testCompleteAndImmediatelyExpandUnlinkedTask() async throws {
        let files = JournalFiles(root: root)
        try await files.append("不带来源的任务", kind: .task, to: day)
        model.connect(to: root)
        try await settle()
        let entry = try XCTUnwrap(model.entries.first)
        XCTAssertTrue(model.beginFocus(entry))
        model.toggleFocusedTask()
        model.endFocus()
        model.showEntry(entry, in: root)
        try await settle()
        XCTAssertEqual(model.requestedEntryID, entry.id)
        XCTAssertEqual(model.entries.first?.kind, .done)
        XCTAssertNil(model.message)
    }

    func testStaleUndoDoesNotBlockEarlierIndependentMove() async throws {
        let files = JournalFiles(root: root)
        let a = try await captureAndOpen()
        model.move(a, to: "2026-12-15")
        try await settle()
        try await files.append("第二件事", kind: .task, to: "2026-12-16")
        model.show(.day, on: "2026-12-16")
        try await settle()
        model.move(try XCTUnwrap(model.entries.first), to: "2026-12-17", follow: true)
        try await settle()
        try await files.append("来自另一设备", kind: .note, to: "2026-12-17")
        model.undoLastMove()
        try await settle()
        XCTAssertNotNil(model.problem)
        XCTAssertTrue(model.canUndoMove)
        model.undoLastMove()
        try await settle()
        XCTAssertFalse(model.canUndoMove)
        let original = try await files.load(day)
        let changed = try await files.load("2026-12-17")
        XCTAssertEqual(JournalMarkdown.entries(in: original, day: day), [a])
        XCTAssertTrue(changed.contains("来自另一设备"))
    }

    func testPlacementOnNegativeCoordinateDisplayAndDisconnectedMonitor() {
        let left = CGRect(x: -1600, y: 30, width: 1600, height: 980)
        let right = CGRect(x: 0, y: 80, width: 1280, height: 720)
        let parent = CGRect(x: 660, y: 200, width: 420, height: 520)
        let bar = FocusPlacement.destination(drop: CGPoint(x: -1599, y: 1009), saved: nil,
                                             parent: parent, screens: [left, right])
        XCTAssertEqual(bar.minX, left.minX + 12)
        XCTAssertEqual(bar.maxY, left.maxY - 12)
        let home = FocusPlacement.destination(drop: nil, saved: bar, parent: parent, screens: [right])
        XCTAssertTrue(right.contains(home))
        XCTAssertEqual(home.midX, parent.midX)
        XCTAssertEqual(home.maxY, parent.maxY)
        let narrow = CGRect(x: 0, y: 0, width: 320, height: 340)
        XCTAssertTrue(narrow.contains(FocusPlacement.frame(center: .zero, visible: narrow)))

        // Top-anchored expansion keeps maxY fixed; bottom-anchored expansion keeps minY fixed
        let topBar = CGRect(x: 800, y: 650, width: 366, height: 86)
        let topExpanded = FocusPlacement.resized(from: topBar, height: 203, visible: right)
        XCTAssertEqual(topExpanded.maxY, topBar.maxY)
        XCTAssertEqual(topExpanded.height, 203)

        let bottomBar = CGRect(x: 800, y: 100, width: 366, height: 86)
        let bottomExpanded = FocusPlacement.resized(from: bottomBar, height: 203, visible: right)
        XCTAssertEqual(bottomExpanded.minY, bottomBar.minY)
        XCTAssertEqual(bottomExpanded.height, 203)
    }

    func testParallelFocusQueueLimitCycleEvictAndLiveSync() async throws {
        let files = JournalFiles(root: root)
        try await files.append("异步对接任务", kind: .task, to: day)
        try await files.append("修复登录超时", kind: .task, to: day)
        try await files.append("整理发版说明", kind: .task, to: day)
        try await files.append("第四项任务", kind: .task, to: day)

        model.connect(to: root)
        try await settle()
        XCTAssertEqual(model.entries.count, 4)
        let (t1, t2, t3, t4) = (model.entries[0], model.entries[1], model.entries[2], model.entries[3])

        XCTAssertTrue(model.beginFocus(t1))
        XCTAssertTrue(model.beginFocus(t2))
        XCTAssertTrue(model.beginFocus(t3))
        XCTAssertEqual(model.focusedItems.count, 3)
        XCTAssertEqual(model.focusedEntry?.id, t3.id)

        // All 3 active -> 4th is rejected cleanly with friendly message
        XCTAssertFalse(model.beginFocus(t4))
        XCTAssertEqual(model.focusedItems.count, 3)
        XCTAssertNotNil(model.message)

        // Cycle active focus & toggle secondary task t1 done directly by ID
        model.cycleFocusedTask(delta: 1)
        XCTAssertEqual(model.focusedEntry?.id, t1.id)
        model.selectFocusedTask(id: t2.id)
        XCTAssertEqual(model.focusedEntry?.id, t2.id)

        model.toggleFocusedTask(id: t1.id)
        try await settle()
        XCTAssertEqual(model.focusedItems.first(where: { $0.id == t1.id })?.entry.kind, .done)
        XCTAssertEqual(model.focusedEntry?.id, t2.id)

        // Now that t1 is completed, adding t4 auto-evicts completed t1
        XCTAssertTrue(model.beginFocus(t4))
        XCTAssertEqual(model.focusedItems.count, 3)
        XCTAssertFalse(model.isFocused(t1))
        XCTAssertEqual(model.focusedEntry?.id, t4.id)

        // Moving focused task t2 updates its entry inside focusedItems seamlessly
        let currentT2 = try XCTUnwrap(model.focusedItems.first(where: { $0.id == t2.id })?.entry)
        model.move(currentT2, to: "2026-12-16")
        try await settle()
        XCTAssertTrue(model.focusedItems.contains { $0.entry.text == "修复登录超时" && $0.entry.day == "2026-12-16" })

        // Removing single tasks preserves remaining queue
        model.removeFocusedTask(id: t4.id)
        XCTAssertEqual(model.focusedItems.count, 2)
        model.endFocus()
        XCTAssertTrue(model.focusedItems.isEmpty)
    }
}
