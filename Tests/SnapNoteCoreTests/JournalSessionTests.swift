import XCTest
@testable import SnapNoteCore

@MainActor
final class JournalSessionTests: XCTestCase {
    private let yesterday = "2026-12-30"
    private let today = "2026-12-31"
    private let tomorrow = "2027-01-01"
    private var root: URL!
    private var model: JournalSession!
    private var now: Date!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapNoteSession-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        now = try XCTUnwrap(JournalDay.date(today))
        model = JournalSession { [unowned self] in self.now }
    }

    override func tearDown() async throws {
        model = nil
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func seed(_ day: String, _ body: String) throws {
        let folder = root.appendingPathComponent("子弹笔记", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try body.write(to: folder.appendingPathComponent("\(day).md"), atomically: true, encoding: .utf8)
    }

    private func settle(expectProblem: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isLoading || model.isWriting {
            guard ContinuousClock.now < deadline else {
                XCTFail("Journal did not settle on \(model.day), loading=\(model.isLoading), writing=\(model.isWriting)",
                        file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        if expectProblem {
            XCTAssertNotNil(model.problem, file: file, line: line)
        } else {
            XCTAssertNil(model.problem, file: file, line: line)
        }
    }

    func testRapidCaptureAndCompletionRefreshTodayWithoutLosingNextInput() async throws {
        model.connect(to: root)
        try await settle()
        XCTAssertEqual(model.day, today)
        XCTAssertTrue(model.entries.isEmpty)
        model.text = ". 复盘移动端动效"
        model.submit()
        model.text = "○ 14:30 和设计评审新原型"
        try await settle()
        XCTAssertEqual(model.text, "○ 14:30 和设计评审新原型")
        XCTAssertEqual(model.progress.pending, 1)
        model.submit()
        try await settle()
        model.choose(.note)
        model.text = "把想法写下来，再决定什么时候做。"
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.map(\.kind), [.task, .event, .note])
        XCTAssertEqual(model.entries.map(\.text), ["复盘移动端动效", "14:30 和设计评审新原型", "把想法写下来，再决定什么时候做。"])
        XCTAssertFalse(model.hasDrafts)
        XCTAssertEqual(model.kind, .note)
        model.setStatus(try XCTUnwrap(model.entries.first), .done)
        try await settle()
        XCTAssertEqual(model.progress.done, 1)
        XCTAssertEqual(model.progress.total, 1)
        XCTAssertTrue(model.markdown.contains("- [x] 复盘移动端动效"))
        XCTAssertEqual(model.days, [today])
    }

    func testReviewOnlyShowsDueTasksWhileSearchIncludesFutureAndOtherKinds() async throws {
        try seed(yesterday, "- [ ] 讨论原型\n- [x] 确认时间\n- [-] 订会议室")
        try seed(today, "- [ ] 修改原型\n- — 讨论纪要")
        try seed(tomorrow, "- [ ] 发布原型\n- ○ 评审原型")
        model.connect(to: root)
        model.showToday(review: true)
        try await settle()
        XCTAssertEqual(model.groups.map(\.id), [today, yesterday])
        XCTAssertEqual(model.groups.flatMap(\.entries).map(\.text), ["修改原型", "讨论原型"])
        XCTAssertTrue(model.days.contains(tomorrow))

        model.show(.search)
        try await settle()
        model.query = "原型  2027"
        XCTAssertEqual(model.groups.map(\.id), [tomorrow])
        XCTAssertEqual(model.groups.first?.entries.map(\.kind), [.task, .event])
        model.showToday()
        try await settle()
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(model.entries.map(\.kind), [.task, .note])
    }

    func testReviewMovesHistoricalTasksToTomorrowOrPickerDateAndRejectsPast() async throws {
        try seed(yesterday, "- [ ] 联系设计师\n- [ ] 安排访谈")
        model.connect(to: root)
        model.showToday(review: true)
        try await settle()
        let first = try XCTUnwrap(model.groups.first?.entries.first)
        model.move(first, to: "2026-12-29")
        XCTAssertNotNil(model.problem)
        XCTAssertFalse(model.isWriting)
        model.move(first, to: JournalDay.adding(1, to: model.today))
        try await settle()
        XCTAssertEqual(model.page, .review)
        let remaining = try XCTUnwrap(model.groups.first?.entries.first)
        XCTAssertEqual(remaining.text, "安排访谈")
        model.pickDate(for: remaining)
        XCTAssertEqual(model.moving, remaining)
        model.cancelPicker()
        XCTAssertNil(model.moving)
        XCTAssertFalse(model.pickingDate)
        model.pickDate(for: remaining)
        model.selectDate("2027-01-07")
        try await settle()
        XCTAssertFalse(model.pickingDate)
        XCTAssertNil(model.moving)
        XCTAssertTrue(model.groups.isEmpty)
        XCTAssertEqual(model.days, [yesterday, tomorrow, "2027-01-07"])
        for (day, text) in [(tomorrow, "联系设计师"), ("2027-01-07", "安排访谈")] {
            model.show(.day, on: day)
            try await settle()
            XCTAssertEqual(model.entries.map(\.text), [text])
            XCTAssertEqual(model.entries.first?.linkedDay, yesterday)
        }
    }

    func testCancelledReviewTaskCanBeRestoredOnItsOriginalDay() async throws {
        try seed(yesterday, "- [ ] 给晓雯发试用邀请")
        model.connect(to: root)
        model.showToday(review: true)
        try await settle()
        model.setStatus(try XCTUnwrap(model.groups.first?.entries.first), .cancelled)
        try await settle()
        XCTAssertTrue(model.groups.isEmpty)
        model.pickDate()
        model.selectDate(yesterday)
        try await settle()
        XCTAssertEqual(model.page, .day)
        XCTAssertEqual(model.progress.cancelled, 1)
        model.setStatus(try XCTUnwrap(model.entries.first), .task)
        try await settle()
        model.showToday(review: true)
        try await settle()
        XCTAssertEqual(model.groups.map(\.id), [yesterday])
        XCTAssertEqual(model.groups.first?.entries.map(\.kind), [.task])
    }

    func testDateChangesKeepDraftsAndRestoreComposingAfterAnEdit() async throws {
        try seed(today, "- [ ] 修改文案")
        model.connect(to: root)
        try await settle()
        model.choose(.event)
        model.text = "下午听讲座"
        let task = try XCTUnwrap(model.entries.first)
        model.beginEditing(task)
        model.text = "修改封面文案"
        model.show(.day, on: yesterday)
        try await settle()
        XCTAssertFalse(model.isEditing)
        XCTAssertEqual(model.text, "")
        model.text = "昨天的草稿"
        model.showToday()
        try await settle()
        XCTAssertTrue(model.isEditing)
        XCTAssertEqual(model.text, "修改封面文案")
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.map(\.text), ["修改封面文案"])
        XCTAssertFalse(model.isEditing)
        XCTAssertEqual(model.text, "下午听讲座")
        XCTAssertEqual(model.kind, .event)
        model.show(.day, on: yesterday)
        try await settle()
        XCTAssertEqual(model.text, "昨天的草稿")
        XCTAssertFalse(model.days.contains(yesterday))
    }

    func testFailedEditPreservesUnsavedTextAndCancelRestoresThePreviousDraft() async throws {
        try seed(today, "- [ ] 修改文案")
        model.connect(to: root)
        try await settle()
        model.text = "稍后上传"
        model.beginEditing(try XCTUnwrap(model.entries.first))
        model.text = "本地修改"
        try seed(today, "- [ ] 外部修改")
        model.submit()
        try await settle(expectProblem: true)
        XCTAssertTrue(model.isEditing)
        XCTAssertEqual(model.text, "本地修改")
        model.cancelEditing()
        model.reload()
        try await settle()
        XCTAssertEqual(model.text, "稍后上传")
        XCTAssertEqual(model.entries.map(\.text), ["外部修改"])
    }

    func testDirectorySwitchIsolatesDraftsReadsWritesAndOrdinaryMarkdown() async throws {
        let ordinary = root.appendingPathComponent("\(today).md")
        let body = "- [ ] 普通便签中的任务\n"
        try body.write(to: ordinary, atomically: true, encoding: .utf8)
        let other = root.appendingPathComponent("其他目录", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        model.connect(to: root)
        try await settle()
        XCTAssertTrue(model.entries.isEmpty)
        model.text = "第一本的任务"
        model.submit()
        model.text = "第一本的草稿"
        model.connect(to: other)
        try await settle()
        XCTAssertEqual(model.text, "")
        XCTAssertTrue(model.days.isEmpty)
        model.text = "第二本的任务"
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.map(\.text), ["第二本的任务"])
        model.show(.search)
        model.query = "第二本"
        model.pickDate()
        model.connect(to: root)
        try await settle()
        XCTAssertEqual(model.page, .day)
        XCTAssertEqual(model.query, "")
        XCTAssertFalse(model.pickingDate)
        XCTAssertEqual(model.entries.map(\.text), ["第一本的任务"])
        XCTAssertEqual(model.text, "第一本的草稿")
        XCTAssertEqual(try String(contentsOf: ordinary, encoding: .utf8), body)
    }

    func testMidnightFollowsOnlyAnIdleTodayAndKeepsDraftOnOriginalDate() async throws {
        now = try XCTUnwrap(JournalDay.calendar.date(bySettingHour: 23, minute: 59, second: 59, of: now))
        model.connect(to: root)
        try await settle()
        now = now.addingTimeInterval(2)
        model.checkDay()
        try await settle()
        XCTAssertEqual(model.day, tomorrow)
        model.text = "跨年草稿"
        now = try XCTUnwrap(JournalDay.calendar.date(byAdding: .day, value: 1, to: now))
        model.reappear()
        try await settle()
        XCTAssertEqual(model.today, "2027-01-02")
        XCTAssertEqual(model.day, tomorrow)
        XCTAssertEqual(model.text, "跨年草稿")
        model.submit()
        try await settle()
        XCTAssertEqual(model.days, [tomorrow])
        now = try XCTUnwrap(JournalDay.date("2027-01-03"))
        model.checkDay()
        try await settle()
        XCTAssertEqual(model.day, tomorrow)
        model.showToday()
        try await settle()
        XCTAssertEqual(model.day, "2027-01-03")
        XCTAssertTrue(model.entries.isEmpty)
    }

    func testEditLeavesLiteralShortcutAndProtectsUnsavedChanges() async throws {
        try seed(today, "- [ ] - 负数\n- [ ] 同事反馈")
        model.connect(to: root)
        try await settle()
        let item = try XCTUnwrap(model.entries.first)
        model.beginEditing(item)
        XCTAssertFalse(model.hasDrafts)
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.first?.text, "- 负数")
        XCTAssertEqual(model.entries.first?.kind, .task)

        model.beginEditing(item)
        model.choose(.event)
        XCTAssertTrue(model.hasDrafts)
        model.beginEditing(try XCTUnwrap(model.entries.last))
        XCTAssertEqual(model.text, "- 负数")
        XCTAssertEqual(model.kind, .event)
        model.text = "改成事件"
        model.beginEditing(item)
        XCTAssertEqual(model.text, "改成事件")
        model.showToday(review: true)
        try await settle()
        model.move(item, to: tomorrow)
        try await settle()
        XCTAssertEqual(model.page, .day)
        XCTAssertEqual(model.text, "改成事件")
        XCTAssertFalse(model.days.contains(tomorrow))
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.first?.kind, .event)
        XCTAssertFalse(model.hasDrafts)
    }

    func testOpenReviewOrSearchDirectlyAfterNotebookChange() async throws {
        try seed(today, "- [ ] 确认计划")
        let other = root.appendingPathComponent("空笔记本", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        model.open(in: other, page: .day)
        try await settle()
        model.open(in: root, page: .review)
        try await settle()
        XCTAssertEqual(model.page, .review)
        XCTAssertEqual(model.groups.first?.entries.first?.text, "确认计划")
        model.open(in: other, page: .search, query: "计划")
        try await settle()
        XCTAssertEqual(model.page, .search)
        XCTAssertEqual(model.query, "计划")
        XCTAssertTrue(model.groups.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("子弹笔记").path))
    }

    func testCancelPickerAndChangeDayWhileSubmitting() async throws {
        model.open(in: root, page: .day)
        try await settle()
        model.text = "提交到原日期"
        model.pickDate()
        model.submit()
        XCTAssertFalse(model.isWriting)
        model.cancelPicker()
        model.submit()
        model.show(.day, on: tomorrow)
        try await settle()
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertEqual(model.text, "")
        XCTAssertEqual(model.days, [today])
        model.showToday()
        try await settle()
        XCTAssertEqual(model.entries.first?.text, "提交到原日期")
        XCTAssertEqual(model.text, "")
    }

    func testJournalDayArithmeticUsesLocalCalendarAcrossLeapDayAndYearBoundary() throws {
        XCTAssertEqual(JournalDay.key(try XCTUnwrap(JournalDay.date(today))), today)
        XCTAssertEqual(JournalDay.adding(1, to: today), tomorrow)
        XCTAssertEqual(JournalDay.adding(-1, to: "2028-03-01"), "2028-02-29")
        XCTAssertEqual(JournalDay.adding(1, to: "2028-02-29"), "2028-03-01")
        XCTAssertNil(JournalDay.date("2027-02-29"))
    }

    func testStartInJournalDefaultsOffAndPersistsAcrossLaunches() throws {
        let suite = "SnapNoteTests.session.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.startInJournal)
        settings.startInJournal = true
        let reopened = AppSettings(defaults: defaults)
        XCTAssertTrue(reopened.startInJournal)
        reopened.startInJournal = false
        XCTAssertFalse(AppSettings(defaults: defaults).startInJournal)
    }
}

extension JournalSessionTests {
    func testSmartPreviewCreatesNothingUntilSubmitAndSavesToTheDisplayedDay() async throws {
        model.connect(to: root)
        try await settle()
        model.text = "周五下午三点开会 #产品"
        let preview = try XCTUnwrap(model.smartPreview)
        XCTAssertEqual(preview.day, tomorrow)
        XCTAssertEqual(preview.kind, .event)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("子弹笔记").path))
        model.submit()
        try await settle()
        XCTAssertEqual(model.day, today)
        XCTAssertEqual(model.messageDay, tomorrow)
        XCTAssertEqual(model.days, [tomorrow])
        XCTAssertTrue(model.text.isEmpty)
        model.show(.day, on: tomorrow)
        try await settle()
        XCTAssertEqual(model.markdown, "# 2027-01-01\n\n- ○ 15:00 开会 #产品\n")
        XCTAssertNil(model.messageDay)
    }

    func testLiteralChoiceIsPerDraftAndSavedEntriesAreNeverRescheduledByEditing() async throws {
        model.connect(to: root)
        try await settle()
        model.text = "明天买咖啡"
        model.useLiteralInput()
        model.show(.day, on: tomorrow)
        try await settle()
        model.text = "#灵感 新产品"
        XCTAssertEqual(model.input?.kind, .note)
        model.choose(.task)
        XCTAssertEqual(model.input?.kind, .task)
        model.show(.day, on: today)
        try await settle()
        XCTAssertTrue(model.usingLiteralInput)
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.first?.text, "明天买咖啡")
        model.text = "明早九点通话"
        XCTAssertEqual(model.smartPreview?.day, tomorrow)
        model.beginEditing(try XCTUnwrap(model.entries.first))
        XCTAssertNil(model.smartPreview)
        model.text = "明天买咖啡豆"
        model.submit()
        try await settle()
        XCTAssertEqual(model.entries.first?.text, "明天买咖啡豆")
        XCTAssertEqual(model.smartPreview?.day, tomorrow)
        model.smartInput = false
        XCTAssertNil(model.smartPreview)
        XCTAssertEqual(model.input?.text, "明早九点通话")
        XCTAssertEqual(model.days, [today])
    }

    func testSmartInputCanBeDisabledAcrossLaunches() throws {
        let suite = "SnapNoteTests.smart.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AppSettings(defaults: defaults)
        XCTAssertTrue(first.smartInput)
        first.smartInput = false
        XCTAssertFalse(AppSettings(defaults: defaults).smartInput)
    }

    private func deferTwice(follow: Bool) async throws -> JournalEntry {
        try seed(yesterday, "- [ ] 准备项目汇报\n")
        model.open(in: root, page: .review)
        try await settle()
        model.move(try XCTUnwrap(model.groups.first?.entries.first), to: today)
        try await settle()
        XCTAssertNil(model.stepPrompt)
        if follow {
            model.showToday()
            try await settle()
        }
        model.move(try XCTUnwrap(model.groups.first?.entries.first), to: tomorrow, follow: follow)
        try await settle()
        return try XCTUnwrap(model.stepPrompt)
    }

    func testStepFocusAndUndoLeaveTheParentPendingAndTheDraftUntouched() async throws {
        let task = try await deferTwice(follow: true)
        model.text = "明天继续写"
        model.startStep(task)
        model.stepText = "  整理上周的三组数据  "
        model.saveStep()
        try await settle()
        XCTAssertNil(model.stepPrompt)
        XCTAssertNil(model.stepEditor)
        XCTAssertEqual(model.entries.count, 1)
        let entry = try XCTUnwrap(model.entries.first)
        XCTAssertEqual(entry.step, "整理上周的三组数据")
        XCTAssertTrue(model.beginFocus(entry))
        XCTAssertTrue(model.focusingStep)
        model.toggleFocusedTask()
        try await settle()
        XCTAssertTrue(model.focusedEntry?.stepDone == true)
        XCTAssertEqual(model.progress.pending, 1)
        XCTAssertEqual(model.progress.done, 0)
        model.toggleFocusedTask()
        try await settle()
        XCTAssertEqual(model.focusedEntry, entry)
        model.endFocus()
        XCTAssertEqual(model.text, "明天继续写")
        model.show(.search)
        model.query = "三组数据"
        try await settle()
        XCTAssertEqual(model.groups.flatMap(\.entries), [entry])
    }

    func testSkippingKeepsBothMovesUndoable() async throws {
        _ = try await deferTwice(follow: true)
        model.skipStep()
        try await settle()
        XCTAssertNil(model.stepPrompt)
        XCTAssertFalse(try XCTUnwrap(model.entries.first).isStepSuggested)
        for key in [today, yesterday] {
            XCTAssertTrue(model.canUndoMove)
            model.undoLastMove()
            try await settle()
            XCTAssertEqual(model.day, key)
            XCTAssertEqual(model.progress.pending, 1)
        }
        XCTAssertFalse(model.canUndoMove)
    }

    func testSkippingNeverMakesOtherEditsUndoable() async throws {
        _ = try await deferTwice(follow: true)
        try seed(tomorrow, model.markdown + "- — 外部追加的内容\n")
        model.skipStep()
        try await settle()
        model.undoLastMove()
        try await settle(expectProblem: true)
        model.reload()
        try await settle()
        XCTAssertEqual(model.entries.map(\.text), ["准备项目汇报", "外部追加的内容"])
        XCTAssertEqual(model.progress.pending, 1)
    }

    func testReviewStepOffersDestinationAndProtectsNewContentOnUndo() async throws {
        let entry = try await deferTwice(follow: false)
        XCTAssertEqual(model.page, .review)
        model.startStep(entry)
        model.stepText = "确认数据"
        model.saveStep()
        try await settle()
        XCTAssertEqual(model.page, .review)
        XCTAssertEqual(model.messageDay, tomorrow)
        model.undoLastMove()
        try await settle(expectProblem: true)
        model.show(.day, on: tomorrow)
        try await settle()
        XCTAssertEqual(model.entries.first?.step, "确认数据")
    }

    func testStaleStepSavePreservesDraftAndExternalContent() async throws {
        let task = try await deferTwice(follow: true)
        model.startStep(task)
        model.stepText = "需要保留的内容"
        XCTAssertTrue(model.hasDrafts)
        try seed(tomorrow, "- [ ] 外部更新\n")
        model.saveStep()
        try await settle(expectProblem: true)
        XCTAssertEqual(model.stepText, "需要保留的内容")
        model.cancelStep()
        XCTAssertFalse(model.hasDrafts)
        model.reload()
        try await settle()
        XCTAssertEqual(model.entries.first?.text, "外部更新")
    }
}
