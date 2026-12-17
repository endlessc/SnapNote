import XCTest
@testable import SnapNoteCore

final class JournalMarkdownTests: XCTestCase {
    private let day = "2026-12-14"

    func testDayKeysAreStrictGregorianDates() {
        for value in ["0001-01-01", "2000-02-29", "2024-02-29", day, "9999-12-31"] {
            XCTAssertTrue(JournalMarkdown.isValidDay(value), value)
        }
        for value in [
            "0000-01-01", "1900-02-29", "2026-02-29", "2026-04-31", "2026-00-10",
            "2026-13-01", "2026-10-00", "2026-1-1", "2026-01-01\n", "２０２６-01-01",
            "2026-01-0+", "2026/01/01", "../\(day)", ""
        ] {
            XCTAssertFalse(JournalMarkdown.isValidDay(value), value)
        }
    }

    func testAllKindsRoundTripAndProgressExcludesInactiveTasks() {
        let kinds: [JournalKind] = [.task, .done, .event, .note, .migrated, .cancelled, .task]
        let rows = kinds.map { JournalMarkdown.line(kind: $0, text: "例") }
        XCTAssertEqual(rows, ["- [ ] 例", "- [x] 例", "- ○ 例", "- — 例", "- [>] 例", "- [-] 例", "- [ ] 例"])
        let entries = JournalMarkdown.entries(in: rows.joined(separator: "\n"), day: day)
        XCTAssertEqual(entries.map(\.kind), kinds)
        XCTAssertEqual(entries.map(\.rawLine), rows)
        let progress = JournalProgress(entries: entries)
        XCTAssertEqual(progress.total, 3)
        XCTAssertEqual(progress.pending, 2)
        XCTAssertEqual(progress.done, 1)
        XCTAssertEqual(progress.migrated, 1)
        XCTAssertEqual(progress.cancelled, 1)
        XCTAssertEqual(progress.fraction, 1.0 / 3.0)
        XCTAssertEqual(JournalProgress(entries: []).fraction, 0)
    }

    func testRapidOverridesFallbackOnlyForExplicitPrefixes() throws {
        let prefixes: [(JournalKind, [String])] = [
            (.task, ["●", ".", "- [ ]"]), (.done, ["×", "- [x]", "- [X]"]),
            (.event, ["○", "o", "- ○"]), (.note, ["—", "-", "- —"])
        ]
        for (kind, group) in prefixes {
            for prefix in group {
                let fallback: JournalKind = kind == .task ? .event : .task
                let item = try XCTUnwrap(JournalMarkdown.rapid("  \(prefix)   看书  ", fallback: fallback))
                XCTAssertEqual(item.kind, kind, prefix)
                XCTAssertEqual(item.text, "看书", prefix)
                XCTAssertNil(JournalMarkdown.rapid("\(prefix)  ", fallback: fallback))
            }
        }
        for kind in [JournalKind.task, .event, .note] {
            XCTAssertEqual(JournalMarkdown.rapid("open", fallback: kind)?.kind, kind)
        }
        XCTAssertEqual(JournalMarkdown.rapid(".git", fallback: .note)?.text, ".git")
        XCTAssertEqual(JournalMarkdown.rapid("-5°C", fallback: .task)?.text, "-5°C")
        XCTAssertEqual(JournalMarkdown.rapid("○ 会议\r\n- [x] 备注", fallback: .task)?.text, "会议 - [x] 备注")
        XCTAssertNil(JournalMarkdown.rapid(" \n\t ", fallback: .event))
    }

    func testAppendsHeaderOnlyOnFirstSaveAndPreservesExistingLineEndings() {
        let first = JournalMarkdown.appending("- ○ 会议", to: "", day: day)
        XCTAssertEqual(first, "# \(day)\n\n- ○ 会议\n")
        XCTAssertEqual(JournalMarkdown.appending("- — 记录", to: first, day: day), first + "- — 记录\n")
        let original = "# 既有标题\r\n\r\n正文  "
        XCTAssertEqual(JournalMarkdown.appending("- ○ 会议", to: original, day: day), original + "\r\n- ○ 会议\r\n")
        XCTAssertEqual(JournalMarkdown.appending("- ○ 会议", to: original, day: "../"), original)
    }

    func testDuplicateLinesHaveStableIdentityAndOnlyOneChanges() throws {
        let content = "说明\r\n\r\n  - [ ] 买菜\r\n  - [ ] 买菜\r\n# 其他\n尾行"
        let entries = JournalMarkdown.entries(in: content, day: day)
        XCTAssertEqual(entries.map(\.lineIndex), [2, 3])
        XCTAssertEqual(Set(entries.map(\.id)).count, 2)
        let last = try XCTUnwrap(entries.last)
        let changed = try XCTUnwrap(JournalMarkdown.replacing(last, in: content, with: "- [x] 买菜"))
        XCTAssertEqual(changed, "说明\r\n\r\n  - [ ] 买菜\r\n  - [x] 买菜\r\n# 其他\n尾行")
        XCTAssertEqual(JournalMarkdown.entries(in: changed, day: day).map(\.id), entries.map(\.id))
        XCTAssertNil(JournalMarkdown.replacing(last, in: changed, with: "- [-] 买菜"))
    }

    func testReplacesOnlyExactOriginalBytesOutsideCodeAndComments() throws {
        let raw = "- [ ] Café"
        let entry = try XCTUnwrap(JournalMarkdown.entries(in: "# 原文\n\(raw)", day: day).first)
        for content in ["# 原文\n- [ ] Cafe\u{301}", "~~~\n\(raw)\n~~~", "<!--\n\(raw)\n-->", raw] {
            XCTAssertNil(JournalMarkdown.replacing(entry, in: content, with: "- [x] Café"))
        }
        let original = "# 原文\n\(raw)\n- [ ] 保留"
        let transferred = JournalMarkdown.line(kind: .done, text: "<!-- 未闭合", linkedDay: day, transferID: "a1")
        for invalid in ["- [x] <!-- 未闭合", "- [x] 一行\n- [x] 另一行", transferred] {
            XCTAssertNil(JournalMarkdown.replacing(entry, in: original, with: invalid))
            XCTAssertEqual(JournalMarkdown.appending(invalid, to: original, day: day), original)
        }
        XCTAssertNotNil(JournalMarkdown.replacing(entry, in: original, with: "- [x] Café <!-- OK -->"))
    }

    func testSkipsCodeCommentsAndUnrelatedMarkdown() {
        let content = """
        # 标题
        - 普通列表
        - [ ]缺空格
        - [ ]
            - [ ] 代码
        ````markdown
        ```
        - [ ] 围栏内
        ````
        ~~~
        - [x] 另一个围栏
        ~~~~
        <!-- 说明
        - ○ 注释中
        -->
        - [X] 完成
        """
        let entries = JournalMarkdown.entries(in: content, day: day)
        XCTAssertEqual(entries.map(\.kind), [.done])
        XCTAssertEqual(entries.first?.text, "完成")
        for unfinished in ["~~~\n", "```md\n", "文字 <!--\n"] {
            XCTAssertEqual(JournalMarkdown.appending("- ○ 会议", to: unfinished, day: day), unfinished)
        }
    }

    func testTransferLinksSurviveStatusChangesAndChainedMigrations() throws {
        let source = "2026-12-13"
        let destination = "2026-12-15"
        let title = "参照 [[2026-12-01]]"
        for kind in [JournalKind.task, .done, .cancelled] {
            let row = JournalMarkdown.line(kind: kind, text: title, linkedDay: source, transferID: "a1")
            let parsed = try XCTUnwrap(JournalMarkdown.entries(in: row, day: day).first)
            XCTAssertEqual(parsed.text, title)
            XCTAssertEqual(parsed.linkedDay, source)
            XCTAssertEqual(parsed.transferID, "a1")
            guard kind == .task else { continue }
            let next = JournalMarkdown.migrating(parsed, to: destination, transferID: "b2")
            XCTAssertEqual(next, "- [>] \(title) ← [[\(source)]] → [[\(destination)]] <!-- snapnote-transfer:b2 -->")
            let moved = try XCTUnwrap(JournalMarkdown.entries(in: next, day: day).first)
            XCTAssertEqual(moved.kind, .migrated)
            XCTAssertEqual(moved.text, title)
            XCTAssertEqual(moved.linkedDay, destination)
            XCTAssertEqual(moved.transferID, "b2")
        }
    }

    func testMalformedOrOrdinaryLinksRemainUserText() throws {
        for text in ["查阅 [[\(day)]]", "查阅 ← [[2026-02-29]]", "查阅 → [[\(day)]]", "查阅 <!-- 自定义 -->"] {
            let entry = try XCTUnwrap(JournalMarkdown.entries(in: "- [ ] " + text, day: day).first)
            XCTAssertEqual(entry.text, text)
            XCTAssertNil(entry.linkedDay)
            XCTAssertNil(entry.transferID)
        }
    }
}
