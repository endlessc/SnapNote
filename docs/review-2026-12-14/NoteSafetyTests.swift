import Foundation
import XCTest
@testable import SnapNoteCore

/// 在两个临时目录中检查保存和重载。断言描述修复后应满足的行为。
@MainActor
final class NoteSafetyTests: XCTestCase {
    private var root: URL!
    private var folderA: URL!
    private var folderB: URL!
    private var suite: String!
    private var settings: AppSettings!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapNoteReview-\(UUID().uuidString)", isDirectory: true)
        folderA = root.appendingPathComponent("A", isDirectory: true)
        folderB = root.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        suite = "SnapNote.Review.\(UUID().uuidString)"
        settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.storageDirectoryPath = folderA.path
    }

    override func tearDown() async throws {
        if let suite { UserDefaults.standard.removePersistentDomain(forName: suite) }
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func read(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private func savedTexts(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
    }

    func testNewTextSurvivesReloadBeforeFirstSave() throws {
        let store = NoteStore(settings: settings)
        let note = try XCTUnwrap(store.activeNote)
        store.updateActiveNoteContent("刚输入的正文")
        store.reloadFromDisk()
        store.flushPendingSave()
        XCTAssertEqual(read(note.url), "刚输入的正文", "重载后首次保存必须保留原文")
    }

    func testFirstAttachmentDoesNotLoseNoteDuringDirectoryEvent() async throws {
        let store = NoteStore(settings: settings)
        let note = try XCTUnwrap(store.activeNote)
        let link = try XCTUnwrap(store.saveAttachment(data: Data([0x89, 0x50, 0x4E, 0x47])))
        let text = "首张截图\n\(link)\n"
        store.updateActiveNoteContent(text)
        // 让真实的目录监听和延迟保存先运行。附件仅用于触发目录创建，无需解码。
        try await Task.sleep(nanoseconds: 1_000_000_000)
        store.flushPendingSave()
        XCTAssertEqual(read(note.url), text, "创建首个附件目录后应保留 Markdown 和图片链接")
    }

    func testSwitchingDirectoriesRebindsSameFilename() throws {
        let a = folderA.appendingPathComponent("日记.md")
        let b = folderB.appendingPathComponent("日记.md")
        try "A 原文".write(to: a, atomically: true, encoding: .utf8)
        try "B 原文".write(to: b, atomically: true, encoding: .utf8)
        let store = NoteStore(settings: settings)
        store.switchStorageDirectory(to: folderB.path)
        XCTAssertEqual(store.activeNote?.content, "B 原文")
        store.updateActiveNoteContent("B 修改后")
        store.flushPendingSave()
        XCTAssertEqual(read(a), "A 原文", "保存 B 不应修改 A")
        XCTAssertEqual(read(b), "B 修改后", "修改应落到 B 中")
    }

    func testBothVersionsSurviveWhenConflictSuffixIsTooLong() throws {
        // 原文件名有效，直接追加冲突后缀会超长。允许缩短副本名或保留本地待保存状态。
        let file = folderA.appendingPathComponent(String(repeating: "x", count: 250) + ".md")
        try "初版".write(to: file, atomically: true, encoding: .utf8)
        let store = NoteStore(settings: settings)
        XCTAssertEqual(store.activeNote?.content, "初版")
        store.updateActiveNoteContent("未保存的本地版本")
        try "外部版本".write(to: file, atomically: true, encoding: .utf8)
        store.reloadFromDisk()
        let saved = try savedTexts(in: folderA)
        XCTAssertTrue(saved.contains("外部版本"))
        XCTAssertTrue(saved.contains("未保存的本地版本") ||
                      store.notes.contains { $0.content == "未保存的本地版本" },
                      "副本未写入时必须保留本地编辑。实际提示为 \(store.conflictMessage ?? "无")")
    }

    func testFailedSaveCannotSilentlyDiscardEditsWhenSwitching() throws {
        let store = NoteStore(settings: settings)
        let pending = try XCTUnwrap(store.activeNote)
        store.updateActiveNoteContent("需要重试的内容")
        // 用临时同名目录使文件写入失败，无需修改权限。
        try FileManager.default.createDirectory(at: pending.url, withIntermediateDirectories: false)
        store.flushPendingSave()
        XCTAssertEqual(store.saveStatusText, "保存失败")
        store.switchStorageDirectory(to: folderB.path)
        XCTAssertTrue(store.notes.contains { $0.content == "需要重试的内容" },
                      "写入失败时应中止切换并保留可重试的修改")
    }
}
