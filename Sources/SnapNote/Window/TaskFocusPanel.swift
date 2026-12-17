import AppKit
import SwiftUI
import SnapNoteCore

/// Keep the main NSPanel and its editor mounted, including cursor, scroll position and undo history.
@MainActor
final class TaskFocusPanel: NSPanel, NSWindowDelegate {
    weak var owner: FloatingPanelController?
    private var settleTask: Task<Void, Never>?
    private var opening = true
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(rect: NSRect, owner: FloatingPanelController) {
        super.init(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: false)
        self.owner = owner
        isReleasedWhenClosed = false
        title = "SnapNote · 只看这件"
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = owner.settings.appearanceMode.panelAppearance
        delegate = self
        let view = FocusBar(model: owner.uiState.journal, settings: owner.settings,
                            expand: { [weak owner] in owner?.expandFocus() },
                            openSource: { [weak owner] in owner?.uiState.revealSource($0) },
                            moveEnded: { [weak self] in self?.scheduleSettlement() })
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        contentView = hosting
        setFrame(rect, display: false)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    override func cancelOperation(_ sender: Any?) { owner?.expandFocus() }

    func present(from source: NSRect) {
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
        makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.09 : 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.86, 0.24, 1)
            if !reduce { animator().setFrame(target, display: true) }
            animator().alphaValue = 1
            owner.panel.animator().alphaValue = 0
        } completionHandler: { [weak self, weak owner] in
            Task { @MainActor in
                guard let self, let owner, owner.focusWindow === self else { return }
                self.opening = false
                owner.panel.orderOut(nil)
                owner.panel.alphaValue = 1
                self.rememberFrame()
            }
        }
    }

    func windowDidMove(_ notification: Notification) {
        if !opening { scheduleSettlement() }
    }

    @objc private func screensChanged() { scheduleSettlement() }

    private func scheduleSettlement() {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            // AppKit can report the end of performDrag before the user releases the mouse.
            repeat { try? await Task.sleep(for: .milliseconds(95)) }
            while !Task.isCancelled && NSEvent.pressedMouseButtons & 1 != 0
            guard !Task.isCancelled, let self, self.owner?.focusWindow === self else { return }
            self.snapToVisibleFrame()
        }
    }

    private func snapToVisibleFrame() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let rect = FocusPlacement.frame(center: CGPoint(x: frame.midX, y: frame.midY), visible: visible)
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
        owner?.settings.focusFrame = SavedWindowFrame(rect: rect)
    }

    func rememberFrame() {
        if !opening { owner?.settings.focusFrame = SavedWindowFrame(rect: frame) }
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
    func presentFocus(at point: NSPoint?) {
        guard uiState.journal.focusedEntry != nil, focusWindow == nil else { return }
        presentationRevision += 1
        let target = FocusPlacement.destination(drop: point, saved: settings.focusFrame?.cgRect,
                     parent: panel.frame, screens: NSScreen.screens.map(\.visibleFrame))
        let bar = TaskFocusPanel(rect: target, owner: self)
        focusWindow = bar
        panel.makeFirstResponder(nil)
        panel.ignoresMouseEvents = true
        bar.present(from: panel.frame)
    }

    func dismissFocus() {
        guard let bar = focusWindow else { return }
        presentationRevision += 1
        panel.orderOut(nil)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        bar.retire(animated: false)
        focusWindow = nil
        uiState.journal.endFocus()
        noteStore.handlePanelWillHide()
    }

    func expandFocus() {
        guard let bar = focusWindow else { return }
        let journal = uiState.journal
        let entry = journal.focusedEntry
        let problem = journal.focusProblem
        presentationRevision += 1
        panel.ignoresMouseEvents = false
        bar.retire(animated: true)
        focusWindow = nil
        journal.endFocus()
        if let entry, problem == nil {
            uiState.revealTask(entry)
        } else {
            journal.reload()
            if let problem { uiState.showToast(problem) }
        }
        panel.alphaValue = 0
        let frame = Self.resolveInitialRect(saved: settings.savedWindowFrame ?? SavedWindowFrame(rect: panel.frame))
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.08 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func handleFocusKey(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let journal = uiState.journal
        if flags.isEmpty {
            switch event.keyCode {
            case 53, 36, 76: expandFocus()
            case 49: if !event.isARepeat { journal.toggleFocusedTask() }
            default: return event
            }
            return nil
        }
        if flags == [.command, .shift] && key == "m" {
            expandFocus()
            uiState.openJournal(review: true)
            return nil
        }
        guard flags == .command else { return event }
        switch key {
        case "w": dismissFocus()
        case "z":
            let done = journal.focusingStep ? journal.focusedEntry?.stepDone == true : journal.focusedEntry?.kind == .done
            if done && !event.isARepeat { journal.toggleFocusedTask() }
        case "n": showAndCreateNewNote()
        case ",": showSettings()
        case "k": expandFocus(); journal.show(.search)
        case "t": showJournal()
        case "[":
            if let entry = journal.focusedEntry, entry.source != nil { uiState.revealSource(entry) }
            else { expandFocus(); uiState.closeJournal() }
        default: return event
        }
        return nil
    }
}
