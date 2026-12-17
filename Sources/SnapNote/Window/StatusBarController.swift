import AppKit
import SnapNoteCore

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let settings: AppSettings
    private let journal: JournalSession
    private let onToggle: () -> Void
    private let onNewNote: () -> Void
    private let onOpenJournal: () -> Void
    private let onRevealFocused: () -> Void
    private let onToggleFocusedDone: () -> Void
    private let onClearFocus: () -> Void
    private let onOpenObsidian: () -> Void
    private let onRevealFinder: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void

    init(
        settings: AppSettings,
        journal: JournalSession,
        onToggle: @escaping () -> Void,
        onNewNote: @escaping () -> Void,
        onOpenJournal: @escaping () -> Void,
        onRevealFocused: @escaping () -> Void,
        onToggleFocusedDone: @escaping () -> Void,
        onClearFocus: @escaping () -> Void,
        onOpenObsidian: @escaping () -> Void,
        onRevealFinder: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.settings = settings
        self.journal = journal
        self.onToggle = onToggle
        self.onNewNote = onNewNote
        self.onOpenJournal = onOpenJournal
        self.onRevealFocused = onRevealFocused
        self.onToggleFocusedDone = onToggleFocusedDone
        self.onClearFocus = onClearFocus
        self.onOpenObsidian = onOpenObsidian
        self.onRevealFinder = onRevealFinder
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let img = NSImage(systemSymbolName: "note.text", accessibilityDescription: "SnapNote")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            button.image = img
            button.toolTip = "SnapNote — 左键呼出/隐藏便签，右键打开菜单"
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            onToggle()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(from: sender)
        } else {
            onToggle()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        // Show live parallel focus capsule status at top when active
        if let active = journal.activeFocusedItem {
            let count = journal.focusedItems.count
            let countLabel = count > 1 ? " (\(count)/\(JournalSession.maxFocusedItems))" : ""
            let rawTitle = active.focusingStep ? (active.entry.step ?? active.entry.text) : active.entry.text
            let titleText = rawTitle.count > 18 ? String(rawTitle.prefix(18)) + "…" : rawTitle

            let headerItem = NSMenuItem(title: "专注中\(countLabel)：\(titleText)", action: nil, keyEquivalent: "")
            headerItem.isEnabled = false
            menu.addItem(headerItem)

            let toggleDone = NSMenuItem(
                title: active.isCompleted ? "恢复当前专注任务" : "完成当前专注任务",
                action: #selector(menuToggleFocusedDone),
                keyEquivalent: ""
            )
            toggleDone.target = self
            menu.addItem(toggleDone)

            let revealFocus = NSMenuItem(title: "在日记中查看专注任务", action: #selector(menuRevealFocused), keyEquivalent: "")
            revealFocus.target = self
            menu.addItem(revealFocus)

            let clearFocus = NSMenuItem(
                title: count > 1 ? "收起全部专注胶囊 (\(count))" : "收起专注胶囊",
                action: #selector(menuClearFocus),
                keyEquivalent: ""
            )
            clearFocus.target = self
            menu.addItem(clearFocus)

            menu.addItem(.separator())
        }

        let toggleItem = NSMenuItem(
            title: "显示 / 隐藏便签 (\(settings.hotkey.displayString))",
            action: #selector(menuToggle),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let newItem = NSMenuItem(title: "新建空白便签", action: #selector(menuNewNote), keyEquivalent: "n")
        newItem.target = self
        menu.addItem(newItem)
        let todayItem = NSMenuItem(title: "今日子弹笔记", action: #selector(menuJournal), keyEquivalent: "t")
        todayItem.target = self
        menu.addItem(todayItem)

        menu.addItem(.separator())

        let obsItem = NSMenuItem(title: "在 Obsidian 中打开便签库", action: #selector(menuOpenObsidian), keyEquivalent: "")
        obsItem.target = self
        menu.addItem(obsItem)

        let finderItem = NSMenuItem(title: "在 Finder 中显示目录", action: #selector(menuRevealFinder), keyEquivalent: "")
        finderItem.target = self
        menu.addItem(finderItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 SnapNote", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggle() { onToggle() }
    @objc private func menuNewNote() { onNewNote() }
    @objc private func menuJournal() { onOpenJournal() }
    @objc private func menuRevealFocused() { onRevealFocused() }
    @objc private func menuToggleFocusedDone() { onToggleFocusedDone() }
    @objc private func menuClearFocus() { onClearFocus() }
    @objc private func menuOpenObsidian() { onOpenObsidian() }
    @objc private func menuRevealFinder() { onRevealFinder() }
    @objc private func menuOpenSettings() { onOpenSettings() }
    @objc private func menuQuit() { onQuit() }
}
