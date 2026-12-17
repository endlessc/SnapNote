import XCTest
@testable import SnapNoteCore

final class RapidInputTests: XCTestCase {
    private let monday = "2026-12-14"
    private let other = "2026-11-20"

    private func parse(_ raw: String, today: String = "2026-12-14", kind: JournalKind = .task,
                       explicit: Bool = false) throws -> RapidInput {
        try XCTUnwrap(RapidInput.parse(raw, fallback: kind, selectedDay: other, today: today, explicitKind: explicit))
    }

    func testQuickCaptureExamples() throws {
        let tomorrow = try parse("明天买咖啡")
        XCTAssertEqual(tomorrow.day, "2026-12-15")
        XCTAssertEqual(tomorrow.kind, .task)
        XCTAssertEqual(tomorrow.text, "买咖啡")
        XCTAssertTrue(tomorrow.recognized)

        let meeting = try parse("周五下午三点开会")
        XCTAssertEqual(meeting.day, "2026-12-18")
        XCTAssertEqual(meeting.kind, .event)
        XCTAssertEqual(meeting.time, "15:00")
        XCTAssertEqual(meeting.text, "15:00 开会")

        let urgent = try parse("! 提交项目方案")
        XCTAssertTrue(urgent.important)
        XCTAssertEqual(urgent.day, other)
        XCTAssertEqual(urgent.text, "! 提交项目方案")
        XCTAssertEqual(urgent.kind, .task)

        let idea = try parse("#灵感 新的产品思路")
        XCTAssertEqual(idea.tags, ["#灵感"])
        XCTAssertEqual(idea.kind, .note)
        XCTAssertEqual(idea.text, "#灵感 新的产品思路")
    }

    func testDayMathIsIndependentOfSelectedPage() throws {
        let friday = "2026-12-18"
        for (input, expected) in [
            ("今天 邮寄", friday), ("星期五会面", friday), ("周一会面", "2026-12-21"),
            ("周日吃饭", "2026-12-20"), ("星期天吃饭", "2026-12-20"),
            ("下周二 看展", "2026-12-22"), ("下星期五 上午10点见", "2026-12-25")
        ] { XCTAssertEqual(try parse(input, today: friday).day, expected, input) }
        XCTAssertEqual(try parse("后天复盘", today: "2026-12-31").day, "2027-01-02")
        XCTAssertEqual(try parse("明天买票", today: "2028-02-28").day, "2028-02-29")
        XCTAssertEqual(try parse("稍后再看").day, other)
        XCTAssertEqual(try parse("今晚八点散步").day, monday)
        XCTAssertEqual(try parse("今晚八点散步").text, "20:00 散步")
        XCTAssertEqual(try parse("明早九点开会").day, "2026-12-15")
        XCTAssertEqual(try parse("明早九点开会").text, "09:00 开会")
        XCTAssertEqual(try parse("下午三点一起吃饭").text, "15:00 一起吃饭")
    }

    func testExplicitDatesAndChineseDates() throws {
        for s in ["2028-02-29 休假", "２０２８／０２／２９ 休假", "2028年2月29日休假", "二〇二八年二月二十九号休假"] {
            let entry = try parse(s)
            XCTAssertEqual(entry.day, "2028-02-29", s)
            XCTAssertEqual(entry.text, "休假")
        }
        XCTAssertEqual(try parse("一月三日出发").day, "2027-01-03")
        XCTAssertEqual(try parse("12月15日提交").day, "2026-12-15")
    }

    func testClockConversions() throws {
        for (prefix, time) in [
            ("凌晨一点", "01:00"), ("上午九点半", "09:30"), ("中午十二点", "12:00"),
            ("中午一点一刻", "13:15"), ("下午两点零五分", "14:05"),
            ("晚上八点三刻", "20:45"), ("十五点三十分", "15:30"),
            ("８：０５", "08:05"), ("早上 7:15", "07:15"), ("23:59", "23:59"),
            ("9点钟", "09:00")
        ] {
            let event = try parse(prefix + " 讨论")
            XCTAssertEqual(event.time, time, prefix)
            XCTAssertEqual(event.text, time + " 讨论", prefix)
            XCTAssertEqual(event.kind, .event, prefix)
            XCTAssertEqual(event.day, other)
        }
    }

    func testPriorityLabelsAndClockTogether() throws {
        let mixed = try parse("！明天 ＃设计 下午２点半 评审 #项目/界面 #设计")
        XCTAssertEqual(mixed.day, "2026-12-15")
        XCTAssertTrue(mixed.important)
        XCTAssertEqual(mixed.time, "14:30")
        XCTAssertEqual(mixed.kind, .event)
        XCTAssertEqual(mixed.tags, ["#设计", "#项目/界面"])
        XCTAssertEqual(mixed.text, "! 14:30 #设计 评审 #项目/界面 #设计")
        XCTAssertTrue(RapidInput.isImportant(mixed.text))
        XCTAssertEqual(RapidInput.tags(in: mixed.text), mixed.tags)
        XCTAssertEqual(try parse("买菜 #生活").kind, .task)
        XCTAssertEqual(try parse("明天 ! 提交草稿").text, "! 提交草稿")
        XCTAssertEqual(try parse("＃设计 新功能").text, "#设计 新功能")
        XCTAssertEqual(RapidInput.tags(in: "#SwiftUI 看板 #学习 #objc_2 #app-design #学习"), ["#SwiftUI", "#学习", "#objc_2", "#app-design"])
    }

    func testManualAndLegacyMarkersOverrideSmartKinds() throws {
        XCTAssertEqual(try parse("明天下午三点回邮件", explicit: true).kind, .task)
        XCTAssertEqual(try parse("#灵感 原型", kind: .event, explicit: true).kind, .event)
        XCTAssertEqual(try parse("上午八点练习", kind: .note, explicit: true).kind, .note)
        XCTAssertEqual(try parse("下午听讲座", kind: .event, explicit: true).text, "下午听讲座")
        for (prefix, kind): (String, JournalKind) in [
            (".", .task), ("●", .task), ("- [ ]", .task), ("○", .event), ("o", .event),
            ("-", .note), ("—", .note), ("- [x]", .done), ("×", .done)
        ] {
            let item = try parse(prefix + " 明天下午三点开会", kind: .note, explicit: true)
            XCTAssertEqual(item.kind, kind, prefix)
            XCTAssertEqual(item.day, "2026-12-15", prefix)
            XCTAssertEqual(item.text, "15:00 开会", prefix)
        }
        XCTAssertEqual(try parse("○ 14:30 和设计评审新原型").text, "14:30 和设计评审新原型")
        for empty in ["", "  ", ". ", "o", "-", "- [ ]", "×"] {
            XCTAssertNil(RapidInput.parse(empty, fallback: .note, selectedDay: other, today: monday))
        }
    }

    func testLiteralsDatesWithoutBodiesAndMalformedTimesAreNotLost() throws {
        for raw in [
            "明天", "周五下午三点", "今天是星期一", "后天性疾病", "明天会更好", "周五的计划",
            "明天25:61开会", "25:00 开会", "09:61 错误", "下午十五点开会", "三点心意",
            "2026-02-29 休假", "2027年4月31日会议", "12月32日 看展",
            "2点钟表", "3小时散步", "下午茶", "明天 9:3 讨论", "下午三点半",
            "https://example.com/#foo", "![图片](attachments/demo.png)", "# 标题", "C# 介绍",
            "这件事我明天再想", "未命名", "open", ".git", "-5°C", "一点想法", "三点建议", "一时兴起",
            "2026-12-14.md", "2026-12-14T09:00", "2026/12-14 日程", "明晚再联系", "今晚十二点开会"
        ] {
            let parsed = try parse(raw)
            XCTAssertEqual(parsed.day, other, raw)
            XCTAssertEqual(parsed.text, raw, raw)
            XCTAssertEqual(parsed.kind, .task, raw)
            XCTAssertFalse(parsed.recognized, raw)
        }
        XCTAssertNil(RapidInput.parse("会议", fallback: .task, selectedDay: "../bad", today: monday))
    }
}
