import AppKit
import SwiftUI
import SnapNoteCore

/// The grip owns the mouse sequence. No task text or file reference goes on the drag pasteboard.
@MainActor
final class JournalDrag: ObservableObject {
    enum Target: Equatable {
        case none, sameDay, past, move(String), focus

        var hint: String {
            switch self {
            case .none: "拖到日期改期，拖出浮窗加入专注胶囊"
            case .sameDay: "留在原日期"
            case .past: "只能移至今天或以后的日期"
            case .move(let day): "松开移至 " + JournalDay.short(day)
            case .focus: "松开，加入专注胶囊"
            }
        }
    }

    @Published private(set) var item: JournalEntry?
    @Published private(set) var target: Target = .none
    let days = NSHashTable<JournalDropDayView>.weakObjects()

    private weak var grip: JournalDragHandleView?
    private weak var uiState: PanelUIState?
    private var origin = NSPoint.zero
    private var pointer = NSPoint.zero
    private var pressed: JournalEntry?
    private var preview: NSPanel?

    func press(_ view: JournalDragHandleView, at point: NSPoint) {
        cancel()
        guard let context = view.context, context.enabled else { return }
        grip = view
        uiState = context.uiState
        origin = point
        pressed = context.entry
        context.uiState.cancelJournalDrag = { [weak self] in self?.cancel() }
    }

    func track(_ view: JournalDragHandleView, at point: NSPoint) {
        guard view === grip else { return }
        guard let window = view.window, let context = view.context,
              context.enabled, pressed == context.entry else { cancel(); return }
        pointer = point
        if item == nil {
            guard hypot(point.x - origin.x, point.y - origin.y) >= 5 else { return }
            item = context.entry
            NSCursor.closedHand.push()
            preview = makePreview(context, in: window)
        }
        let (next, anchor) = destination(at: point, in: window, context: context)
        if target != next {
            target = next
            if case .move = next, !context.reduceMotion {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        if let preview {
            position(preview, at: window.convertPoint(toScreen: anchor))
            if !preview.isVisible { preview.orderFrontRegardless() }
        }
    }

    /// A compact header can finish laying out after the pointer has stopped moving.
    func refreshWeek() {
        guard item != nil, let grip else { return }
        track(grip, at: pointer)
    }

    func release(_ view: JournalDragHandleView, at point: NSPoint) {
        guard view === grip else { return }
        guard let context = view.context, context.enabled, let entry = pressed,
              let window = view.window, entry == context.entry,
              context.model.groups.contains(where: { $0.entries.contains(entry) })
        else { cancel(); return }
        let dragging = item != nil
        let clicked = hypot(point.x - origin.x, point.y - origin.y) < 5 && view.bounds.contains(view.convert(point, from: nil))
        let (result, _) = destination(at: point, in: window, context: context)
        let releasePoint = window.convertPoint(toScreen: point)
        cancel()
        if !dragging {
            if clicked { context.model.pickDate(for: entry) }
            return
        }
        switch result {
        case .move(let day): context.model.move(entry, to: day, follow: true)
        case .focus: context.uiState.focusTask(entry, at: releasePoint)
        default: break
        }
    }

    func cancel() {
        if item != nil { NSCursor.pop() }
        preview?.orderOut(nil)
        preview?.contentView = nil
        preview = nil
        uiState?.cancelJournalDrag = nil
        uiState = nil
        grip = nil
        pressed = nil
        if item != nil { item = nil }
        if target != .none { target = .none }
    }

    func cancelIfTracking(_ view: JournalDragHandleView) {
        if grip === view { cancel() }
    }

    private func destination(at point: NSPoint, in window: NSWindow, context: JournalDragHandle) -> (Target, NSPoint) {
        // Re-read real hit regions on mouse-up. Resizing the panel cannot commit a cached hover.
        let screenPoint = window.convertPoint(toScreen: point)
        guard window.frame.insetBy(dx: -24, dy: -24).contains(screenPoint) else { return (.focus, point) }
        for view in days.allObjects where view.window === window && !view.isHiddenOrHasHiddenAncestor {
            let rect = view.convert(view.bounds, to: nil)
            guard !rect.isEmpty, rect.insetBy(dx: -1, dy: -4).contains(point) else { continue }
            if view.day == context.entry.day { return (.sameDay, point) }
            guard view.day >= context.model.today, JournalMarkdown.isValidDay(view.day) else { return (.past, point) }
            return (.move(view.day), context.reduceMotion ? point : NSPoint(x: rect.midX, y: rect.minY))
        }
        return (.none, point)
    }

    private func makePreview(_ context: JournalDragHandle, in window: NSWindow) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 78),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: JournalDragPreview(
            drag: self, text: context.entry.text, theme: context.theme, reduceMotion: context.reduceMotion
        ))
        return panel
    }

    private func position(_ panel: NSPanel, at anchor: NSPoint) {
        let size = panel.frame.size
        var x = anchor.x + 3
        var y = anchor.y - size.height - 2
        if case .move = target { x = anchor.x - size.width / 2 }
        if let bounds = NSScreen.screens.first(where: { $0.frame.contains(anchor) })?.visibleFrame {
            if y < bounds.minY { y = anchor.y + 3 }
            x = max(bounds.minX, min(x, bounds.maxX - size.width))
            y = max(bounds.minY, min(y, bounds.maxY - size.height))
        }
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }
}

private struct JournalDragPreview: View {
    @ObservedObject var drag: JournalDrag
    let text: String
    let theme: NoteTheme
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: drag.target == .focus ? "rectangle.compress.vertical" : "calendar")
                .font(.system(size: 15, weight: .medium))
            VStack(alignment: .leading, spacing: 3) {
                Text(text).font(.system(size: 13, weight: .semibold))
                Text(drag.target.hint).font(.system(size: 11.5)).opacity(0.86)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(1)
        .foregroundStyle(theme.paper)
        .padding(.horizontal, 13)
        .frame(width: 234, height: 52)
        .background(theme.ink, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 7, y: 3)
        .rotationEffect(.degrees(!reduceMotion && drag.target == .none ? -2 : 0))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: drag.target)
        .frame(width: 260, height: 78)
    }
}

struct JournalDragHandle: NSViewRepresentable {
    let entry: JournalEntry
    let model: JournalSession
    let uiState: PanelUIState
    let drag: JournalDrag
    let theme: NoteTheme
    let reduceMotion: Bool

    var enabled: Bool {
        entry.kind == .task && !model.isLoading && !model.isWriting && !model.pickingDate &&
            !uiState.isSettingsOpen && uiState.isJournalOpen
    }

    func makeNSView(context: Context) -> JournalDragHandleView { JournalDragHandleView() }

    func updateNSView(_ view: JournalDragHandleView, context: Context) {
        view.context = self
        view.identifier = NSUserInterfaceItemIdentifier("journal-grip:" + entry.id)
        view.toolTip = "点按改期，拖到上方日期改期，拖出浮窗加入专注胶囊"
    }

    static func dismantleNSView(_ view: JournalDragHandleView, coordinator: ()) {
        view.context?.drag.cancelIfTracking(view)
        view.context = nil
    }
}

final class JournalDragHandleView: NSView {
    var context: JournalDragHandle?
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) { context?.drag.press(self, at: event.locationInWindow) }
    override func mouseDragged(with event: NSEvent) { context?.drag.track(self, at: event.locationInWindow) }
    override func mouseUp(with event: NSEvent) { context?.drag.release(self, at: event.locationInWindow) }
}

struct JournalDropDay: NSViewRepresentable {
    let day: String
    let drag: JournalDrag

    func makeNSView(context: Context) -> JournalDropDayView {
        let view = JournalDropDayView()
        drag.days.add(view)
        return view
    }

    func updateNSView(_ view: JournalDropDayView, context: Context) {
        view.day = day
        view.identifier = NSUserInterfaceItemIdentifier("journal-day:" + day)
    }
}

final class JournalDropDayView: NSView {
    var day = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
