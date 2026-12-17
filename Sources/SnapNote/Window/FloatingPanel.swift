import AppKit
import SwiftUI
import Combine
import SnapNoteCore

/// Custom NSPanel engineered for instant floating over fullscreen macOS Spaces without Space-switching.
final class FloatingPanel: NSPanel {
    var onEscapePressed: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        minSize = NSSize(width: 320, height: 340)
        maxSize = NSSize(width: 960, height: 1100)

        // Hide standard traffic-light buttons for clean sticky-note top bar
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        if let client = firstResponder as? NSTextInputClient, client.hasMarkedText() {
            return
        }
        onEscapePressed?()
    }
}

@MainActor
final class PanelUIState: ObservableObject {
    @Published var isWindowPinned: Bool = false
    @Published var isSwitcherOpen: Bool = false
    @Published var isSettingsOpen: Bool = false
    @Published var isShowingModalChild: Bool = false
    @Published var toastMessage: String?
    @Published var toastUndoLabel: String?
    var toastUndoAction: (() -> Void)?
    @Published var focusEditorTrigger: Int = 0

    @Published private(set) var isJournalOpen = false
    let journal = JournalSession()

    weak var settings: AppSettings?
    var switcherQuery = ""
    weak var owner: FloatingPanelController?
    @Published var linkedEntries: [JournalEntry] = []
    @Published var schedulingSource: JournalSource?
    var schedulingIdentity: String?
    @Published var revealSelection: NSRange?
    @Published var revealRevision = 0
    var cancelJournalDrag: (() -> Void)?
    var linkLookup: Task<Void, Never>?
    var linkIdentity: String?
    var subscriptions: Set<AnyCancellable> = []

    func enterJournal() {
        cancelJournalDrag?()
        cancelSelectionDate()
        dismissToast()
        isSettingsOpen = false
        isSwitcherOpen = false
        isJournalOpen = true
    }

    func openJournal(review: Bool = false, search: String? = nil) {
        guard let settings else { return }
        enterJournal()
        let page: JournalPage = search != nil ? .search : review ? .review : .day
        journal.open(in: settings.storageDirectoryURL, page: page, query: search ?? "")
    }

    func searchNotes(_ text: String = "") {
        cancelSelectionDate()
        isSettingsOpen = false
        switcherQuery = text
        if isJournalOpen { closeJournal() }
        isSwitcherOpen = true
    }

    func closeJournal() {
        cancelJournalDrag?()
        isJournalOpen = false
        journal.cancelPicker()
        focusEditorTrigger += 1
        refreshLinks()
    }

    func refocus() {
        if isJournalOpen { journal.reappear() }
        else { focusEditorTrigger += 1; refreshLinks() }
    }

    private var toastTask: Task<Void, Never>?

    func showToast(_ message: String, undoLabel: String? = nil, undoAction: (() -> Void)? = nil) {
        toastMessage = message
        toastUndoLabel = undoAction == nil ? nil : (undoLabel ?? "撤销")
        toastUndoAction = undoAction
        toastTask?.cancel()
        let duration: UInt64 = undoAction == nil ? 2_000_000_000 : 4_200_000_000
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            self?.dismissToast()
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toastMessage = nil
        toastUndoLabel = nil
        toastUndoAction = nil
    }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    let panel: FloatingPanel
    let noteStore: NoteStore
    let settings: AppSettings
    let uiState: PanelUIState

    private var localKeyMonitor: Any?
    private var focusCancellable: Any?
    private var onHotkeyChanged: ((HotKeyCombo) -> Bool)?
    private var previousApp: NSRunningApplication?
    private var hasShownOnce: Bool = false
    var focusWindow: TaskFocusPanel?
    var presentationRevision = 0

    init(
        noteStore: NoteStore,
        settings: AppSettings,
        uiState: PanelUIState,
        onHotkeyChanged: @escaping (HotKeyCombo) -> Bool
    ) {
        self.noteStore = noteStore
        self.settings = settings
        self.uiState = uiState
        self.onHotkeyChanged = onHotkeyChanged

        let initialRect = Self.resolveInitialRect(saved: settings.savedWindowFrame)
        self.panel = FloatingPanel(contentRect: initialRect)

        super.init()

        self.panel.delegate = self
        self.panel.onEscapePressed = { [weak self] in
            self?.handleEscape()
        }

        applyAppearance(settings.appearanceMode)
        uiState.settings = settings
        uiState.bind(to: self)
        if settings.startInJournal { uiState.openJournal() }

        let rootView = SnapNoteRootView(
            noteStore: noteStore,
            settings: settings,
            uiState: uiState,
            onTogglePinWindow: { [weak self] in self?.toggleWindowPin() },
            onHotkeyChanged: { [weak self] combo in self?.onHotkeyChanged?(combo) ?? false },
            onOpenImagePreview: { [weak self] url in self?.openImagePreview(url: url) }
        )

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = NoteTheme.cornerRadius
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true
        panel.contentView = hostingView

        focusCancellable = uiState.journal.$focusedItems
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items in
                if items.isEmpty {
                    self?.retireFocusWindowIfNeeded(animated: true)
                }
            }

        installLocalShortcutMonitor()
    }

    deinit {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    var isVisible: Bool {
        panel.isVisible || focusWindow != nil
    }

    func toggle() {
        if panel.isVisible && panel.isKeyWindow {
            hide(restorePreviousApp: true)
        } else if panel.isVisible && !panel.isKeyWindow {
            if uiState.isWindowPinned {
                focusPanel()
            } else {
                hide(restorePreviousApp: true)
            }
        } else {
            // When focus capsule is active, global hotkey jumps straight into Notes for instant capture
            // without disturbing the persistent focus queue.
            if focusWindow != nil {
                uiState.isSwitcherOpen = false
                uiState.isSettingsOpen = false
                uiState.closeJournal()
            }
            show()
        }
    }

    func show() {
        presentationRevision += 1
        // Remember previously frontmost app so explicit dismissal returns focus smoothly
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }

        applyAppearance(settings.appearanceMode)

        // Ensure frame sits on a connected visible screen
        let validRect = Self.resolveInitialRect(saved: settings.savedWindowFrame ?? SavedWindowFrame(rect: panel.frame))
        panel.setFrame(validRect, display: false)

        // Show immediately from cached memory (zero UI wait), then run incremental disk check in background
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSApp.activate(ignoringOtherApps: false)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        if !uiState.isSettingsOpen { uiState.refocus() }

        if hasShownOnce {
            noteStore.refreshFromDiskInBackground()
        } else {
            // NoteStore.init already loaded disk moments earlier on first launch
            hasShownOnce = true
        }
    }

    func focusPanel() {
        panel.orderFrontRegardless()
        panel.makeKey()
        if !uiState.isSettingsOpen { uiState.refocus() }
    }

    func hide(restorePreviousApp: Bool = true) {
        guard panel.isVisible else { return }
        presentationRevision += 1
        let revision = presentationRevision
        uiState.cancelJournalDrag?()
        uiState.cancelSelectionDate()
        uiState.isSwitcherOpen = false
        uiState.isSettingsOpen = false
        noteStore.handlePanelWillHide()
        persistWindowFrame()

        let appToRestore = restorePreviousApp ? previousApp : nil

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, revision == self.presentationRevision else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                if let prev = appToRestore, !prev.isTerminated {
                    prev.activate(options: [])
                }
            }
        })
    }

    func showAndCreateNewNote() {
        uiState.cancelSelectionDate()
        uiState.closeJournal()
        noteStore.createNewNote(selectImmediately: true)
        if !panel.isVisible {
            show()
        } else {
            uiState.isSwitcherOpen = false
            uiState.isSettingsOpen = false
            focusPanel()
        }
    }

    func showJournal() {
        uiState.openJournal()
        if !panel.isVisible { show() } else { focusPanel() }
    }

    func showSettings() {
        uiState.cancelSelectionDate()
        uiState.isSwitcherOpen = false
        uiState.isSettingsOpen = true
        if !panel.isVisible {
            show()
        } else {
            focusPanel()
        }
    }

    func toggleWindowPin() {
        uiState.isWindowPinned.toggle()
        uiState.showToast(uiState.isWindowPinned ? "已钉住置顶（点外部不隐藏）" : "已恢复自动隐藏模式")
    }

    func applyAppearance(_ mode: AppearanceMode) {
        panel.appearance = mode.panelAppearance
        focusWindow?.appearance = mode.panelAppearance
        ImagePreviewController.shared.applyAppearance(mode)
    }

    private func handleEscape() {
        if let cancel = uiState.cancelJournalDrag { cancel(); return }
        if uiState.schedulingSource != nil { uiState.cancelSelectionDate(); return }
        if ImagePreviewController.shared.isVisible {
            ImagePreviewController.shared.close()
            return
        }
        if uiState.isSettingsOpen {
            uiState.isSettingsOpen = false
            uiState.refocus()
            return
        }
        if uiState.isSwitcherOpen {
            uiState.isSwitcherOpen = false
            uiState.focusEditorTrigger += 1
            return
        }
        if uiState.isJournalOpen {
            let journal = uiState.journal
            if journal.stepEditor != nil { journal.cancelStep(); return }
            if journal.pickingDate { journal.cancelPicker(); return }
            if journal.page != .day { journal.show(.day); return }
            if journal.isEditing && !journal.isWriting { journal.cancelEditing(); return }
        }
        hide(restorePreviousApp: true)
    }

    private func openImagePreview(url: URL) {
        uiState.isShowingModalChild = true
        ImagePreviewController.shared.show(url: url, settings: settings) { [weak self] in
            self?.uiState.isShowingModalChild = false
            self?.panel.makeKey()
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard panel.isVisible else { return }
        uiState.cancelJournalDrag?()
        if uiState.isWindowPinned || uiState.isShowingModalChild || ImagePreviewController.shared.isVisible {
            _ = noteStore.flushPendingSave()
            return
        }
        // Respect whichever app (or focus capsule) the user clicked instead of yanking focus back
        hide(restorePreviousApp: false)
    }

    func windowDidMove(_ notification: Notification) {
        persistWindowFrame()
    }

    func windowDidResize(_ notification: Notification) {
        persistWindowFrame()
    }

    private func persistWindowFrame() {
        guard panel.frame.width >= 300, panel.frame.height >= 300 else { return }
        settings.savedWindowFrame = SavedWindowFrame(rect: panel.frame)
    }

    // MARK: - Local Keyboard Shortcuts (Active inside SnapNote)

    private func installLocalShortcutMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if let bar = self.focusWindow, bar.isKeyWindow || event.window === bar {
                return self.handleFocusKey(event)
            }
            guard self.panel.isKeyWindow else { return event }

            // Let Settings hotkey recorder consume raw key events uninterrupted
            if self.uiState.isSettingsOpen && HotKeyRecorderState.shared.isRecording {
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // Esc: let active Chinese/CJK IME cancel its composition bar before hiding panel
            if event.keyCode == 53 {
                if let client = self.panel.firstResponder as? NSTextInputClient, client.hasMarkedText() {
                    return event
                }
                self.handleEscape()
                return nil
            }

            if self.uiState.isJournalOpen, !self.uiState.isSettingsOpen, self.uiState.journal.stepEditor != nil {
                if flags == .command && chars == "w" { self.hide(); return nil }
                return event
            }
            if self.uiState.schedulingSource != nil && flags == .command && ["n", ","].contains(chars) {
                self.uiState.cancelSelectionDate()
            }
            // ⌘T — Toggle Bullet Journal (Today) <-> Notes seamlessly
            if flags == .command && chars == "t" {
                if self.uiState.isJournalOpen && !self.uiState.isSettingsOpen {
                    let journal = self.uiState.journal
                    if journal.page == .day && journal.day == journal.today && !journal.pickingDate {
                        self.uiState.closeJournal()
                    } else {
                        journal.showToday()
                    }
                } else {
                    self.uiState.openJournal()
                }
                return nil
            }
            // ⌘[ — Return to Notes from Bullet Journal
            if flags == .command && chars == "[" && self.uiState.isJournalOpen && !self.uiState.isSettingsOpen {
                self.uiState.closeJournal()
                return nil
            }
            if flags == [.command, .shift] && chars == "m" {
                self.uiState.openJournal(review: true)
                return nil
            }
            if self.uiState.isJournalOpen && !self.uiState.isSettingsOpen {
                let journal = self.uiState.journal
                if flags == .command && chars == "z", journal.canUndoMove,
                   !journal.isEditing, journal.page != .search, journal.text.isEmpty,
                   (self.panel.firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
                    journal.undoLastMove()
                    return nil
                }
                if flags == .command && chars == "k" {
                    journal.show(journal.page == .search ? .day : .search)
                    return nil
                }
                if flags == .command, journal.page == .day, !journal.pickingDate,
                   let kind = ["1": JournalKind.task, "2": .event, "3": .note][chars] {
                    journal.choose(kind)
                    return nil
                }
            }

            // ⌘N — New Note
            if flags == .command && chars == "n" {
                self.uiState.isSwitcherOpen = false
                self.uiState.isSettingsOpen = false
                self.uiState.closeJournal()
                self.noteStore.createNewNote(selectImmediately: true)
                return nil
            }

            // ⌘K — Quick Switcher
            if flags == .command && chars == "k" {
                if self.uiState.isSwitcherOpen {
                    self.uiState.isSwitcherOpen = false
                    self.uiState.focusEditorTrigger += 1
                } else {
                    self.uiState.searchNotes()
                }
                return nil
            }

            // ⌘⇧P — Toggle Pin Window
            if flags == [.command, .shift] && chars == "p" {
                self.toggleWindowPin()
                return nil
            }

            // ⌘, — Settings
            if flags == .command && chars == "," {
                self.uiState.isSwitcherOpen = false
                self.uiState.isSettingsOpen.toggle()
                if !self.uiState.isSettingsOpen { self.uiState.refocus() }
                return nil
            }

            // ⇧⌘C — Copy All Markdown
            if flags == [.command, .shift] && chars == "c" {
                let text = self.uiState.isJournalOpen ? self.uiState.journal.markdown : self.noteStore.activeNote?.content
                if let text, !text.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self.uiState.showToast("已复制全文 Markdown")
                }
                return nil
            }

            // ⌘W — Hide panel (never destroy it)
            if flags == .command && chars == "w" {
                self.hide(restorePreviousApp: true)
                return nil
            }

            return event
        }
    }

    // MARK: - Multi-Monitor Safe Frame Placement

    static func resolveInitialRect(saved: SavedWindowFrame?) -> NSRect {
        let screens = NSScreen.screens
        let mouseLoc = NSEvent.mouseLocation
        let activeScreen = screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main ?? screens.first
        let visibleFrame = activeScreen?.visibleFrame ?? NSRect(x: 200, y: 200, width: 1440, height: 900)

        if let saved {
            let rect = saved.cgRect
            // Check if saved frame reasonably overlaps any currently connected screen
            if let matchedScreen = screens.first(where: { $0.visibleFrame.intersects(rect) }) {
                let vf = matchedScreen.visibleFrame
                let w = min(max(320, rect.width), vf.width - 24)
                let h = min(max(340, rect.height), vf.height - 24)
                let x = min(max(vf.minX + 12, rect.origin.x), vf.maxX - w - 12)
                let y = min(max(vf.minY + 12, rect.origin.y), vf.maxY - h - 12)
                return NSRect(x: x, y: y, width: w, height: h)
            }
        }

        // Center-upper position on screen under mouse cursor
        let size = SavedWindowFrame.defaultSize
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.midY - size.height / 2 + 40
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}
