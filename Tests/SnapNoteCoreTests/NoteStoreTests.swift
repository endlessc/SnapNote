import XCTest
import Carbon.HIToolbox
@testable import SnapNoteCore

@MainActor
final class NoteStoreTests: XCTestCase {
    private var tempVaultRoot: URL!
    private var notesDir: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapNoteTests-\(UUID().uuidString)", isDirectory: true)
        tempVaultRoot = base.appendingPathComponent("lelede", isDirectory: true)
        notesDir = tempVaultRoot.appendingPathComponent("便签", isDirectory: true)
        try FileManager.default.createDirectory(
            at: tempVaultRoot.appendingPathComponent(".obsidian", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)

        defaultsSuiteName = "com.chenzhao.SnapNote.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDown() async throws {
        if let defaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
        }
        if let base = tempVaultRoot?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private func makeSettings() -> AppSettings {
        let s = AppSettings(defaults: defaults)
        s.storageDirectoryPath = notesDir.path
        return s
    }

    func testEmptyDraftAutoDiscardedWithoutCreatingDiskFile() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        // Initially creates 1 empty draft in memory, zero .md files on disk
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertTrue(store.notes[0].isNewDraft)
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: notesDir.path)
            .filter { $0.hasSuffix(".md") }
        XCTAssertTrue(filesBefore.isEmpty)

        // Type real content into first note & save
        store.updateActiveNoteContent("# 第一条灵感\n内容正文")
        store.flushPendingSave()
        let firstId = store.activeNoteId!

        // Create second blank draft, don't type anything, then switch back to first
        let second = store.createNewNote(selectImmediately: true)
        XCTAssertEqual(store.notes.count, 2)
        store.selectNote(id: firstId)

        // Empty second draft should be auto-discarded from memory and disk
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertFalse(store.notes.contains { $0.id == second.id })
        let filesAfter = try FileManager.default.contentsOfDirectory(atPath: notesDir.path)
            .filter { $0.hasSuffix(".md") }
        XCTAssertEqual(filesAfter, [firstId])
    }

    func testSwitcherHidesOnlyUnwrittenEmptyDrafts() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)
        let draft = try XCTUnwrap(store.activeNote)
        settings.togglePin(filename: draft.filename)
        store.updateActiveNoteContent("  \n\t")
        for query in ["", "未命名便签", draft.filename] {
            let result = store.filteredNotes(query: query)
            XCTAssertTrue(result.pinned.isEmpty && result.recent.isEmpty)
        }
        store.updateActiveNoteContent("刚刚输入，还未保存")
        XCTAssertTrue(store.activeNote?.isNewDraft == true)
        XCTAssertEqual(store.filteredNotes(query: "刚刚").pinned.map(\.id), [draft.id])
        store.updateActiveNoteContent("")
        XCTAssertTrue(store.filteredNotes(query: "").pinned.isEmpty)
        store.handlePanelWillHide()
        store.handlePanelDidShow()
        XCTAssertTrue(store.filteredNotes(query: "").recent.isEmpty)

        // A real empty Markdown document can still be opened and edited.
        let file = notesDir.appendingPathComponent("真实空文件.md")
        try Data().write(to: file)
        store.reloadFromDisk()
        XCTAssertEqual(store.filteredNotes(query: "").recent.map(\.id), [file.lastPathComponent])
        XCTAssertEqual(store.filteredNotes(query: "真实空文件").recent.map(\.id), [file.lastPathComponent])
    }

    func testDraftCleanupCannotDeleteNewlyArrivedFile() throws {
        let store = NoteStore(settings: makeSettings())
        let draft = try XCTUnwrap(store.activeNote)
        let external = Data("由其他设备同步的文件".utf8)
        try external.write(to: draft.url)
        store.discardEmptyDrafts(except: nil)
        XCTAssertEqual(try Data(contentsOf: draft.url), external)
        store.reloadFromDisk()
        XCTAssertEqual(store.activeNote?.content, "由其他设备同步的文件")
    }

    func testUndoLastTrashAfterTypingInReplacementDraftPreservesBothNotes() throws {
        let store = NoteStore(settings: makeSettings())
        store.updateActiveNoteContent("删掉的那一条")
        XCTAssertTrue(store.flushPendingSave().allSucceeded)
        let original = try XCTUnwrap(store.activeNote)
        XCTAssertTrue(store.trashNote(id: original.id))
        let draft = try XCTUnwrap(store.activeNote)
        XCTAssertTrue(draft.isNewDraft && draft.isEffectivelyEmpty)
        XCTAssertNotEqual(original.id, draft.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.url.path))
        XCTAssertTrue(store.filteredNotes(query: "").recent.isEmpty)
        store.updateActiveNoteContent("接着写的新内容")
        XCTAssertEqual(store.filteredNotes(query: "").recent.map(\.id), [draft.id])
        XCTAssertTrue(store.restoreLastTrashedNote())
        XCTAssertTrue(store.flushPendingSave().allSucceeded)
        XCTAssertEqual(try String(contentsOf: original.url, encoding: .utf8), "删掉的那一条")
        XCTAssertEqual(try String(contentsOf: draft.url, encoding: .utf8), "接着写的新内容")
        XCTAssertEqual(store.filteredNotes(query: "").recent.count, 2)
    }

    func testPinningDoesNotPolluteMarkdownFrontmatter() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        store.updateActiveNoteContent("# 重要便签\n- [ ] 做测试")
        store.flushPendingSave()
        let note = try XCTUnwrap(store.activeNote)

        settings.togglePin(filename: note.filename)
        XCTAssertTrue(settings.isPinned(filename: note.filename))

        let diskText = try String(contentsOf: note.url, encoding: .utf8)
        XCTAssertEqual(diskText, "# 重要便签\n- [ ] 做测试")
        XCTAssertFalse(diskText.contains("---"))
        XCTAssertFalse(diskText.contains("pinned:"))
    }

    func testTitleDerivationAndStableFilename() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        store.updateActiveNoteContent("# 原始标题\n正文明细")
        store.flushPendingSave()
        let originalFilename = try XCTUnwrap(store.activeNote?.filename)
        XCTAssertEqual(store.activeNote?.title, "原始标题")

        // Editing the first line updates displayed title, NEVER renames the .md file
        store.updateActiveNoteContent("# 改过的标题\n正文明细")
        store.flushPendingSave()
        XCTAssertEqual(store.activeNote?.filename, originalFilename)
        XCTAssertEqual(store.activeNote?.title, "改过的标题")
    }

    func testAttachmentSavingAndObsidianWikiLinkResolution() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let mdLink = try XCTUnwrap(store.saveAttachment(data: fakePNG, fileExtension: "png"))
        XCTAssertTrue(mdLink.hasPrefix("![](attachments/"))
        XCTAssertTrue(mdLink.hasSuffix(".png)"))

        let parsedTarget = try XCTUnwrap(MarkdownLineParser.extractImageTarget(from: mdLink))
        let resolvedStd = store.resolveAttachmentURL(for: parsedTarget)
        XCTAssertNotNil(resolvedStd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolvedStd!.path))

        // Also test Obsidian WikiLink ![[vault-root-img.png]] stored at vault root
        let vaultRootImg = tempVaultRoot.appendingPathComponent("vault-root-img.png")
        try fakePNG.write(to: vaultRootImg)
        let wikiTarget = try XCTUnwrap(MarkdownLineParser.extractImageTarget(from: "![[vault-root-img.png]]"))
        let resolvedWiki = store.resolveAttachmentURL(for: wikiTarget)
        XCTAssertEqual(resolvedWiki?.standardizedFileURL, vaultRootImg.standardizedFileURL)
    }

    func testExternalCleanHotReloadAndSimultaneousConflictProtection() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        store.updateActiveNoteContent("# 初始内容")
        store.flushPendingSave()
        let note = try XCTUnwrap(store.activeNote)

        // 1. Clean external edit (no local dirty edits) -> hot-reloads cleanly with no conflict copy
        try "# 初始内容\n来自手机 Obsidian 的补充".write(to: note.url, atomically: true, encoding: .utf8)
        store.reloadFromDisk(initialLoad: false)
        XCTAssertEqual(store.activeNote?.content, "# 初始内容\n来自手机 Obsidian 的补充")
        XCTAssertNil(store.conflictMessage)

        // 2. Simultaneous edit conflict -> local dirty change + external disk change -> NEVER overwrite!
        store.updateActiveNoteContent("# 初始内容\n本地未保存的改动")
        // Simulate external write occurring before our debounced save fires
        try "# 初始内容\nObsidian 另一端同时改动".write(to: note.url, atomically: true, encoding: .utf8)
        store.reloadFromDisk(initialLoad: false)

        XCTAssertNotNil(store.conflictMessage)
        let allFiles = try FileManager.default.contentsOfDirectory(atPath: notesDir.path)
            .filter { $0.hasSuffix(".md") }
        XCTAssertTrue(allFiles.contains(where: { $0.contains("冲突副本") }), "Expected conflict copy in \(allFiles)")
    }

    func testTrashMovesMarkdownButPreservesAttachments() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47])
        let mdLink = try XCTUnwrap(store.saveAttachment(data: fakePNG, fileExtension: "png"))
        let attTarget = try XCTUnwrap(MarkdownLineParser.extractImageTarget(from: mdLink))
        let attURL = try XCTUnwrap(store.resolveAttachmentURL(for: attTarget))

        store.updateActiveNoteContent("# 准备删除的便签\n\(mdLink)")
        store.flushPendingSave()
        let noteId = try XCTUnwrap(store.activeNoteId)
        let noteURL = try XCTUnwrap(store.activeNote?.url)

        XCTAssertTrue(store.trashNote(id: noteId))
        XCTAssertFalse(FileManager.default.fileExists(atPath: noteURL.path))
        XCTAssertTrue(store.filteredNotes(query: "").recent.isEmpty)
        XCTAssertTrue(store.filteredNotes(query: "").pinned.isEmpty)
        XCTAssertTrue(store.activeNote?.isNewDraft == true)
        // Attachment MUST remain intact
        XCTAssertTrue(FileManager.default.fileExists(atPath: attURL.path))

        // Undo trash restores the exact file and content back into the store
        XCTAssertTrue(store.restoreLastTrashedNote())
        XCTAssertTrue(FileManager.default.fileExists(atPath: noteURL.path))
        XCTAssertEqual(store.activeNote?.id, noteId)
        XCTAssertEqual(store.filteredNotes(query: "").recent.map(\.id), [noteId])
        XCTAssertEqual(store.activeNote?.content, "# 准备删除的便签\n\(mdLink)")
    }

    func testObsidianDeepLinkAndSearchOrdering() throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        store.updateActiveNoteContent("# 苹果备忘思路\n关于 SwiftUI")
        store.flushPendingSave()
        let n1 = try XCTUnwrap(store.activeNote)

        let n2 = store.createNewNote(selectImmediately: true)
        store.updateActiveNoteContent("# 买菜清单\n燕麦奶")
        store.flushPendingSave()

        // Pin n1 so it sorts ahead of newer n2
        settings.togglePin(filename: n1.filename)
        let res = store.filteredNotes(query: "")
        XCTAssertEqual(res.pinned.map(\.id), [n1.id])
        XCTAssertEqual(res.recent.map(\.id), [n2.id])

        // Full-text body search
        let search = store.filteredNotes(query: "SwiftUI")
        XCTAssertEqual(search.pinned.map(\.id), [n1.id])
        XCTAssertTrue(search.recent.isEmpty)

        // Obsidian deep link points to lelede vault
        let obsURL = try XCTUnwrap(store.obsidianURL(for: n1))
        XCTAssertEqual(obsURL.scheme, "obsidian")
        XCTAssertTrue(obsURL.absoluteString.contains("vault=lelede"))
    }

    func testHotkeyConflictDetection() {
        XCTAssertEqual(HotKeyCombo.defaultCombo.displayString, "⌥⇧N")
        XCTAssertNil(HotKeyCombo.defaultCombo.conflictDescription)

        let alfred = HotKeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey))
        XCTAssertEqual(alfred.displayString, "⌥Space")
        XCTAssertNotNil(alfred.conflictDescription)

        let pixpin = HotKeyCombo(keyCode: UInt32(kVK_F1), carbonModifiers: UInt32(controlKey))
        XCTAssertEqual(pixpin.displayString, "⌃F1")
        XCTAssertNotNil(pixpin.conflictDescription)
    }

    func testNewDraftSurvivesReloadBeforeFirstSaveAndAttachmentWatcher() async throws {
        let settings = makeSettings()
        let store = NoteStore(settings: settings)
        let draft = try XCTUnwrap(store.activeNote)

        store.updateActiveNoteContent("刚输入尚未落盘的内容")
        store.reloadFromDisk()
        XCTAssertTrue(store.notes.contains { $0.id == draft.id && $0.content == "刚输入尚未落盘的内容" })
        _ = store.flushPendingSave()
        XCTAssertEqual(try String(contentsOf: draft.url, encoding: .utf8), "刚输入尚未落盘的内容")

        // Second scenario: fresh draft + first attachment creation triggers real directory watcher
        let draft2 = store.createNewNote(selectImmediately: true)
        let link = try XCTUnwrap(store.saveAttachment(data: Data([0x89, 0x50, 0x4E, 0x47])))
        let body = "首张截图\n\(link)\n"
        store.updateActiveNoteContent(body)
        try await Task.sleep(nanoseconds: 700_000_000)
        _ = store.flushPendingSave()
        XCTAssertEqual(try String(contentsOf: draft2.url, encoding: .utf8), body)
    }

    func testSwitchDirectoryIsolatesURLsPinsAndAbortsOnSaveFailure() throws {
        let dirB = tempVaultRoot.appendingPathComponent("便签B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let fileA = notesDir.appendingPathComponent("日记.md")
        let fileB = dirB.appendingPathComponent("日记.md")
        try "A 原文".write(to: fileA, atomically: true, encoding: .utf8)
        try "B 原文".write(to: fileB, atomically: true, encoding: .utf8)

        let settings = makeSettings()
        let store = NoteStore(settings: settings)
        settings.togglePin(filename: "日记.md")
        XCTAssertTrue(settings.isPinned(filename: "日记.md"))

        // Switch to B -> pins are isolated per directory & URL must rebind to B
        XCTAssertTrue(store.switchStorageDirectory(to: dirB.path))
        XCTAssertFalse(settings.isPinned(filename: "日记.md"))
        XCTAssertEqual(store.activeNote?.content, "B 原文")
        store.updateActiveNoteContent("B 修改后")
        _ = store.flushPendingSave()
        XCTAssertEqual(try String(contentsOf: fileA, encoding: .utf8), "A 原文")
        XCTAssertEqual(try String(contentsOf: fileB, encoding: .utf8), "B 修改后")

        // Switch back to A -> A's pin is still preserved!
        XCTAssertTrue(store.switchStorageDirectory(to: notesDir.path))
        XCTAssertTrue(settings.isPinned(filename: "日记.md"))

        // Blocked save must abort directory switch and keep unsaved note recoverable
        let blocked = store.createNewNote(selectImmediately: true)
        store.updateActiveNoteContent("需要重试的未保存正文")
        try FileManager.default.createDirectory(at: blocked.url, withIntermediateDirectories: false)
        let flush = store.flushPendingSave()
        XCTAssertFalse(flush.allSucceeded)
        XCTAssertEqual(store.saveStatusText, "保存失败")

        XCTAssertFalse(store.switchStorageDirectory(to: dirB.path))
        XCTAssertEqual(settings.storageDirectoryURL, notesDir.standardizedFileURL)
        XCTAssertTrue(store.notes.contains { $0.content == "需要重试的未保存正文" })
    }

    func testConflictCopyLongFilenameAndBlockedCopyPreservesBothVersions() throws {
        // 1. 250-char filename -> truncates safely and writes conflict copy
        let longFile = notesDir.appendingPathComponent(String(repeating: "x", count: 250) + ".md")
        try "初版".write(to: longFile, atomically: true, encoding: .utf8)
        let settings = makeSettings()
        let store = NoteStore(settings: settings)

        store.updateActiveNoteContent("未保存的本地版本")
        try "外部版本".write(to: longFile, atomically: true, encoding: .utf8)
        store.reloadFromDisk()

        let mdContents = try FileManager.default.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertTrue(mdContents.contains("外部版本"))
        XCTAssertTrue(mdContents.contains("未保存的本地版本"))

        // 2. When save path encounters external conflict AND conflict copy cannot be written -> must NOT overwrite external disk file!
        let protectedFile = notesDir.appendingPathComponent("guarded.md")
        try "基线".write(to: protectedFile, atomically: true, encoding: .utf8)
        store.reloadFromDisk()
        store.selectNote(id: "guarded.md")
        store.updateActiveNoteContent("本地改动")

        // Make storage directory read-only so conflict copy write fails on save path
        try "磁盘外部重要内容".write(to: protectedFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: notesDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notesDir.path) }

        let saved = store.saveNoteImmediately(id: "guarded.md")
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: protectedFile, encoding: .utf8), "磁盘外部重要内容")
        XCTAssertEqual(store.activeNote?.content, "本地改动")
    }
}
