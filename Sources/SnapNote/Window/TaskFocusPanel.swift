import AppKit
import SwiftUI
import SnapNoteCore

/// Independent persistent desktop focus capsule (holds 1–3 parallel tasks) that coexists with the main Notes/Journal panel.
@MainActor
final class TaskFocusPanel: NSPanel, NSWindowDelegate {
    weak var owner: FloatingPanelController?
    private var settleTask: Task<Void, Never>?
    private var opening = true
    var isQueueExpanded = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(rect: NSRect, owner: FloatingPanelController) {
        super.init(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: false)
        self.owner = owner
        isReleasedWhenClosed = false
        title = "SnapNote · 专注胶囊"
        isFloatingPanel = true
        // Sit one notch above the main floating note panel so the capsule never disappears behind notes.
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = owner.settings.appearanceMode.panelAppearance
        delegate = self

        let view = FocusBar(
            model: owner.uiState.journal,
            settings: owner.settings,
            openInJournal: { [weak owner] entry in owner?.revealFocusedInJournal(entry: entry) },
            openNotes: { [weak owner] in owner?.openNotesBesideFocus() },
            openSource: { [weak owner] entry in owner?.uiState.revealSource(entry) },
            removeTask: { [weak owner] id in owner?.removeFocusedTask(id: id) },
            clearAll: { [weak owner] in owner?.dismissFocus() },
            heightChanged: { [weak self] height, expanded in
                self?.isQueueExpanded = expanded
                self?.updateHeight(height, animated: true)
            },
            moveEnded: { [weak self] in self?.scheduleSettlement() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        contentView = hosting
        setFrame(rect, display: false)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    override func cancelOperation(_ sender: Any?) {
        // Resign focus gracefully without destroying the user's active focus queue.
        resignKey()
    }

    func present(from source: NSRect, hideParent: Bool) {
        guard let owner else { return }
        let target = frame
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduce {
            let dx = min(26, max(-26, (source.midX - target.midX) * 0.18))
            let dy = min(26, max(-26, (source.midY - target.midY) * 0.18))
            setFrame(target.offsetBy(dx: dx, dy: dy), display: false)
        }
        alphaValue = 0
        orderFrontRegardless()
        if hideParent { makeKey() }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.09 : 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.86, 0.24, 1)
            if !reduce { animator().setFrame(target, display: true) }
            animator().alphaValue = 1
            if hideParent { owner.panel.animator().alphaValue = 0 }
        } completionHandler: { [weak self, weak owner] in
            Task { @MainActor in
                guard let self, let owner, owner.focusWindow === self else { return }
                self.opening = false
                if hideParent {
                    owner.panel.orderOut(nil)
                    owner.panel.alphaValue = 1
                }
                self.rememberFrame()
            }
        }
    }

    func updateHeight(_ targetHeight: CGFloat, animated: Bool) {
        guard abs(frame.height - targetHeight) > 0.5 else { return }
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let nextRect = FocusPlacement.resized(from: frame, height: targetHeight, visible: visible)
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setFrame(nextRect, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(nextRect, display: true)
            }
        }
        rememberAnchorFrame(from: nextRect)
    }

    func moveToDropPoint(_ point: NSPoint) {
        let screens = NSScreen.screens.map(\.visibleFrame)
        let currentSize = frame.size
        let target = FocusPlacement.destination(
            drop: point,
            saved: nil,
            parent: owner?.panel.frame ?? frame,
            screens: screens,
            size: currentSize
        )
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            setFrame(target, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(target, display: true)
            }
        }
        rememberAnchorFrame(from: target)
    }

    func windowDidMove(_ notification: Notification) {
        if !opening { scheduleSettlement() }
    }

    @objc private func screensChanged() { scheduleSettlement() }

    private func scheduleSettlement() {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(95)) }
            while !Task.isCancelled && NSEvent.pressedMouseButtons & 1 != 0
            guard !Task.isCancelled, let self, self.owner?.focusWindow === self else { return }
            self.snapToVisibleFrame()
        }
    }

    private func snapToVisibleFrame() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let rect = FocusPlacement.frame(
            center: CGPoint(x: frame.midX, y: frame.midY),
            visible: visible,
            size: frame.size
        )
        if rect != frame {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                setFrame(rect, display: true)
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    animator().setFrame(rect, display: true)
                }
            }
        }
        rememberAnchorFrame(from: rect)
    }

    func rememberFrame() {
        if !opening { rememberAnchorFrame(from: frame) }
    }

    /// Always persist the collapsed 86pt anchor frame so next launch starts compact at the anchored edge.
    private func rememberAnchorFrame(from rect: CGRect) {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else {
            owner?.settings.focusFrame = SavedWindowFrame(rect: rect)
            return
        }
        let collapsed = FocusPlacement.resized(from: rect, height: FocusPlacement.size.height, visible: visible)
        owner?.settings.focusFrame = SavedWindowFrame(rect: collapsed)
    }

    func retire(animated: Bool) {
        settleTask?.cancel()
        rememberFrame()
        ignoresMouseEvents = true
        if !animated { orderOut(nil); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            animator().alphaValue = 0
        } completionHandler: { [self] in
            Task { @MainActor in self.orderOut(nil) }
        }
    }
}

extension FloatingPanelController {
    /// Shows or updates the persistent focus capsule. When `hideParent` is true (drag tear-off),
    /// hides the main panel; when false (clicking row focus button), keeps Journal open for quick multi-pinning.
    func presentFocus(at point: NSPoint?, hideParent: Bool = false) {
        guard !uiState.journal.focusedItems.isEmpty else { return }
        if let existing = focusWindow {
            existing.orderFrontRegardless()
            if let point {
                existing.moveToDropPoint(point)
                if hideParent { hide(restorePreviousApp: false) }
            }
            return
        }

        let target = FocusPlacement.destination(
            drop: point,
            saved: settings.focusFrame?.cgRect,
            parent: panel.frame,
            screens: NSScreen.screens.map(\.visibleFrame)
        )
        let bar = TaskFocusPanel(rect: target, owner: self)
        focusWindow = bar
        bar.present(from: panel.frame, hideParent: hideParent)
    }

    /// Retires only the focus capsule without hiding or disturbing the main Notes/Journal panel.
    func dismissFocus() {
        uiState.journal.endFocus()
        retireFocusWindowIfNeeded(animated: true)
    }

    func removeFocusedTask(id: String) {
        uiState.journal.removeFocusedTask(id: id)
        if uiState.journal.focusedItems.isEmpty {
            retireFocusWindowIfNeeded(animated: true)
        }
    }

    func retireFocusWindowIfNeeded(animated: Bool) {
        guard let bar = focusWindow, uiState.journal.focusedItems.isEmpty else { return }
        bar.retire(animated: animated)
        focusWindow = nil
    }

    /// Opens the main panel directly to Notes while keeping the focus capsule pinned on screen.
    func openNotesBesideFocus() {
        uiState.isSwitcherOpen = false
        uiState.isSettingsOpen = false
        uiState.closeJournal()
        if !panel.isVisible {
            show()
        } else {
            focusPanel()
        }
    }

    /// Reveals a focused task inside the main panel's Journal WITHOUT closing the focus capsule.
    func revealFocusedInJournal(entry: JournalEntry? = nil) {
        let journal = uiState.journal
        let target = entry ?? journal.focusedEntry
        let problem = journal.focusProblem
        if let target, problem == nil {
            uiState.revealTask(target)
        } else {
            uiState.openJournal()
            journal.reload()
            if let problem { uiState.showToast(problem) }
        }
        if !panel.isVisible {
            show()
        } else {
            focusPanel()
        }
    }

    func handleFocusKey(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let journal = uiState.journal

        if flags.isEmpty {
            switch event.keyCode {
            case 48: // Tab -> next parallel task
                journal.cycleFocusedTask(delta: 1)
            case 125: // Down arrow -> next parallel task
                journal.cycleFocusedTask(delta: 1)
            case 126: // Up arrow -> previous parallel task
                journal.cycleFocusedTask(delta: -1)
            case 36, 76: // Return -> view task in Journal (keep capsule)
                revealFocusedInJournal()
            case 49: // Space -> toggle active task done
                if !event.isARepeat { journal.toggleFocusedTask() }
            case 53: // Esc -> release capsule key focus (do not destroy queue)
                focusWindow?.resignKey()
            default:
                return event
            }
            return nil
        }

        if flags == .shift && event.keyCode == 48 { // Shift+Tab -> previous task
            journal.cycleFocusedTask(delta: -1)
            return nil
        }

        if flags == [.command, .shift] {
            switch key {
            case "m":
                uiState.openJournal(review: true)
                if !panel.isVisible { show() } else { focusPanel() }
                return nil
            case "w":
                dismissFocus()
                return nil
            default:
                return event
            }
        }

        guard flags == .command else { return event }
        switch key {
        case "w":
            if let current = journal.activeFocusedItem {
                removeFocusedTask(id: current.id)
            } else {
                dismissFocus()
            }
        case "z":
            if let item = journal.activeFocusedItem, item.isCompleted, !event.isARepeat {
                journal.toggleFocusedTask(id: item.id)
            }
        case "n":
            showAndCreateNewNote()
        case ",":
            showSettings()
        case "k":
            uiState.searchNotes()
            if !panel.isVisible { show() } else { focusPanel() }
        case "t":
            showJournal()
        case "[":
            if let entry = journal.focusedEntry, entry.source != nil {
                uiState.revealSource(entry)
            } else {
                openNotesBesideFocus()
            }
        default:
            return event
        }
        return nil
    }
}
