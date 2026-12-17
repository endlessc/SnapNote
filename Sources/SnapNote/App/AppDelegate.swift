import AppKit
import Combine
import SnapNoteCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: AppSettings!
    private var noteStore: NoteStore!
    private var uiState: PanelUIState!
    private var panelController: FloatingPanelController!
    private var statusBarController: StatusBarController!
    private var hotKeyManager: GlobalHotKeyManager!
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu-bar utility: no Dock icon, no Cmd+Tab entry
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        // Single-instance check: if another SnapNote is already running, ask it to show via distributed notification and exit cleanly
        let bundleID = Bundle.main.bundleIdentifier ?? "com.chenzhao.SnapNote"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if running.count > 1 {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.chenzhao.SnapNote.showPanel"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        // Listen for re-open notification from a duplicate launch
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.chenzhao.SnapNote.showPanel"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.panelController?.show()
            }
        }

        settings = AppSettings()
        noteStore = NoteStore(settings: settings)
        uiState = PanelUIState()
        hotKeyManager = GlobalHotKeyManager()

        // First-run Launch at Login setup (enabled by default as agreed, user can toggle off in Settings)
        if !settings.didInitializeLaunchAtLogin {
            settings.didInitializeLaunchAtLogin = true
            if settings.launchAtLogin && Bundle.main.bundlePath.hasSuffix(".app") {
                LaunchAtLoginManager.setEnabled(true)
            }
        }
        settings.launchAtLogin = LaunchAtLoginManager.isEnabled

        panelController = FloatingPanelController(
            noteStore: noteStore,
            settings: settings,
            uiState: uiState,
            onHotkeyChanged: { [weak self] newCombo in
                self?.registerHotKey(newCombo) ?? false
            }
        )

        statusBarController = StatusBarController(
            settings: settings,
            journal: uiState.journal,
            onToggle: { [weak self] in self?.panelController.toggle() },
            onNewNote: { [weak self] in self?.panelController.showAndCreateNewNote() },
            onOpenJournal: { [weak self] in self?.panelController.showJournal() },
            onRevealFocused: { [weak self] in self?.panelController.revealFocusedInJournal() },
            onToggleFocusedDone: { [weak self] in self?.uiState.journal.toggleFocusedTask() },
            onClearFocus: { [weak self] in self?.panelController.dismissFocus() },
            onOpenObsidian: { [weak self] in self?.noteStore.openStorageInObsidian() },
            onRevealFinder: { [weak self] in self?.noteStore.revealDirectoryInFinder() },
            onOpenSettings: { [weak self] in self?.panelController.showSettings() },
            onQuit: { NSApp.terminate(nil) }
        )

        // React to appearance changes immediately
        settings.$appearanceMode
            .dropFirst()
            .sink { [weak self] mode in
                self?.panelController.applyAppearance(mode)
            }
            .store(in: &cancellables)

        _ = registerHotKey(settings.hotkey)

        // Stay silently in the menu bar when auto-launched at macOS login; show immediately on manual open
        if !LaunchAtLoginManager.wasLaunchedAtLogin() {
            panelController.show()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let noteStore else { return .terminateNow }
        if let journal = uiState?.journal {
            if journal.isWriting {
                uiState.showToast("正在写入子弹笔记，请保存完成后再退出")
                return .terminateCancel
            }
            if journal.hasDrafts {
                let alert = NSAlert()
                alert.messageText = "子弹笔记中还有未提交的文字"
                alert.informativeText = "回车提交后才会保存。现在退出会丢弃未提交的草稿。"
                alert.addButton(withTitle: "取消退出")
                alert.addButton(withTitle: "放弃草稿并退出")
                guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            }
        }
        let flush = noteStore.flushPendingSave()
        guard !flush.allSucceeded else {
            return .terminateNow
        }

        panelController?.show()
        let alert = NSAlert()
        alert.messageText = "有 \(flush.failedNoteIds.count) 篇便签未能成功保存"
        alert.informativeText = "写入当前目录失败（可能受磁盘空间、权限或同名目录影响）。建议取消退出后先复制备份或排查问题。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "仍要退出")
        let response = alert.runModal()
        return response == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = noteStore?.flushPendingSave()
        noteStore?.discardEmptyDrafts(except: nil)
        hotKeyManager?.unregister()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panelController?.show()
        return false
    }

    @discardableResult
    private func registerHotKey(_ combo: HotKeyCombo) -> Bool {
        let ok = hotKeyManager.register(combo: combo) { [weak self] in
            self?.panelController.toggle()
        }
        if !ok {
            uiState.showToast("快捷键 \(combo.displayString) 注册失败，已保留原快捷键 \(settings.hotkey.displayString)")
        }
        return ok
    }

    /// Installs a standard Edit menu so ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z / ⇧⌘Z route natively to NSTextView and SwiftUI TextField.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 SnapNote", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
