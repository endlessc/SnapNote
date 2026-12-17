import XCTest
@testable import SnapNoteCore

final class NotePreviewTests: XCTestCase {
    func testSingleLineHasNoRedundantPreview() {
        XCTAssertEqual(NoteItem.derivePreview(from: " \n\t "), "空白便签")
        XCTAssertEqual(NoteItem.derivePreview(from: " \n请小李确认出差时间\n\n"), "")
        XCTAssertEqual(NoteItem.derivePreview(from: "# 周会准备"), "")
        XCTAssertEqual(NoteItem.derivePreview(from: "- [ ] 更新测试安排"), "")
    }

    func testImagesKeepTheirPlaceholder() {
        XCTAssertEqual(NoteItem.derivePreview(from: "![](attachments/screen.png)"), "[图片]")
        XCTAssertEqual(NoteItem.derivePreview(from: "![[screen.png]]"), "[图片]")
        XCTAssertEqual(NoteItem.derivePreview(from: "标题\n![[screen.png]]\n说明"), "[图片] · 说明")
    }

    func testPlainPreviewUsesOnlyFirstThreeDetailsAndRemovesListMarkers() {
        let content = "# 阅读清单\n\n- 设计心理学\n  * 交互设计精髓\n+ 设计中的设计\n第四本"
        XCTAssertEqual(NoteItem.derivePreview(from: content), "设计心理学 · 交互设计精髓 · 设计中的设计")
        XCTAssertEqual(NoteItem.derivePreview(from: "标题\n 正文 \n\n-5°C\n**重点**\n末尾"), "正文 · -5°C · **重点**")
    }

    func testChecklistShowsProgressAndFirstPendingTask() {
        let content = """
        # 周会准备
        - [x] 汇总上周反馈
        - [ ] 和设计确认交付时间
        - [ ] 更新测试安排
        明天 10 点前发出会议材料。
        """
        XCTAssertEqual(NoteItem.derivePreview(from: content), "1/3 已完成 · 和设计确认交付时间")
        XCTAssertEqual(NoteItem.derivePreview(from: "* [X] 已读\n+ [x] 已归档"), "2/2 已完成")
        XCTAssertEqual(NoteItem.derivePreview(from: "标题\n一\n二\n三\n  + [ ] 跟进"), "0/1 已完成 · 跟进")
    }

    func testFencedCodeDoesNotContributeTasks() {
        let content = """
        # 示例
        ````markdown
        ```
        - [ ] 代码中的示例
        ````
        ~~~
        - [x] 另一个示例
        ~~~
        - [ ] 实际任务
        """
        XCTAssertEqual(NoteItem.derivePreview(from: content), "0/1 已完成 · 实际任务")
        XCTAssertEqual(NoteItem.derivePreview(from: "标题\n说明\n```\n- [ ] 未关闭的围栏"), "说明")
    }

    func testEditingRefreshesPreviewAndKeepsRawMarkdownSearchable() {
        var item = NoteItem(
            filename: "Test.md",
            url: URL(fileURLWithPath: "/tmp/Test.md"),
            content: "# 任务",
            modifiedAt: Date()
        )
        XCTAssertEqual(item.preview, "")
        item.content = "# 任务\n* [X] Draft\n+ [ ] Review"
        XCTAssertEqual(item.preview, "1/2 已完成 · Review")
        XCTAssertEqual(item.searchableLowercased, "任务\n# 任务\n* [x] draft\n+ [ ] review\ntest.md")
        XCTAssertEqual(item.content, "# 任务\n* [X] Draft\n+ [ ] Review")
    }
}
