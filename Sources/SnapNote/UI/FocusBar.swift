import AppKit
import SwiftUI
import SnapNoteCore

/// An independent desktop surface. Motion is triggered by an action, never by an idle timer.
struct FocusBar: View {
    @ObservedObject var model: JournalSession
    @ObservedObject var settings: AppSettings
    let expand: () -> Void
    let openSource: (JournalEntry) -> Void
    let moveEnded: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var hovering = false
    @State private var checking = false
    @State private var arrived = false
    @State private var finishRevision = 0
    @State private var lastVisible: JournalEntry?

    private var theme: NoteTheme { settings.appearanceMode.theme(systemIsDark: scheme == .dark) }
    private var dark: Bool { theme == .graphite }
    private var complete: Bool {
        let item = model.focusedEntry ?? lastVisible
        return model.focusingStep ? item?.stepDone == true : item?.kind == .done
    }
    private var accent: Color { complete ? (dark ? Color.mint : Color(red: 0.08, green: 0.48, blue: 0.38)) : theme.accent }
    private var light: Color { complete ? .mint : theme.journalGlow }
    private var accentRamp: LinearGradient {
        LinearGradient(colors: [accent, light], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }
    private var motion: Animation? { reduced ? nil : .spring(duration: 0.32, bounce: 0.18) }

    var body: some View {
        ZStack {
            if let entry = model.focusedEntry ?? lastVisible {
                surface
                HStack(spacing: 12) {
                    toggle
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.focusingStep ? entry.step ?? entry.text : entry.text)
                            .font(.system(size: min(17, max(14, settings.fontSize)), weight: .semibold))
                            .lineLimit(2).truncationMode(.tail)
                            .foregroundStyle(complete ? theme.secondary : theme.ink)
                            .strikethrough(complete, color: accent)
                            .help(entry.text)
                            .allowsHitTesting(false)
                        details(entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action: expand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(hovering ? accent : theme.secondary)
                            .frame(width: 30, height: 30)
                            .background(accent.opacity(hovering ? 0.13 : 0.075), in: Circle())
                    }
                    .buttonStyle(SubtleChromeButtonStyle(shape: .circle))
                    .help("展开到这条任务（Esc）")
                    .accessibilityLabel("展开到任务所在日期")
                }
                .padding(.horizontal, 16).padding(.top, 4)
                .background(FocusDragSurface(onDoubleClick: expand, moveEnded: moveEnded))
                .scaleEffect(arrived || reduced ? 1 : 0.965)
                .opacity(arrived || reduced ? 1 : 0.78)
                .animation(motion, value: arrived)
                Capsule()
                    .fill(accentRamp)
                    .frame(width: hovering ? 48 : 34, height: 3)
                    .shadow(color: light.opacity(0.45), radius: 3)
                    .opacity(hovering ? 0.92 : 0.48)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 5)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FocusDragSurface(onDoubleClick: expand, moveEnded: moveEnded))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [light.opacity(dark ? 0.68 : 0.52),
                theme.ink.opacity(0.09), accent.opacity(hovering ? 0.55 : 0.25)],
                startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .environment(\.noteTheme, theme)
        .onHover { hovering = $0 }
        .onAppear { arrived = true }
        // Keep the committed label visible for the 120 ms exit fade.
        .onChange(of: model.focusedEntry, initial: true) { _, entry in
            if let entry { lastVisible = entry }
        }
        .onChange(of: complete) { _, now in
            guard now, !reduced else { return }
            finishRevision += 1
        }
        .animation(motion, value: hovering)
        .animation(motion, value: complete)
        .buttonStyle(.plain)
    }

    private var surface: some View {
        ZStack {
            if !opaque { Rectangle().fill(.ultraThinMaterial) }
            theme.paper.opacity(opaque ? 1 : (dark ? 0.89 : 0.92))
            RadialGradient(colors: [light.opacity(hovering ? 0.26 : 0.16), .clear],
                           center: UnitPoint(x: 0.08, y: 0.2), startRadius: 0, endRadius: 137)
            RadialGradient(colors: [accent.opacity(dark ? 0.13 : 0.075), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 95)
            if !reduced {
                // The short reflection is composited behind text, away from the controls.
                Rectangle().fill(LinearGradient(colors: [.clear, light.opacity(0.16), .clear],
                                                 startPoint: .leading, endPoint: .trailing))
                    .frame(width: 95)
                    .rotationEffect(.degrees(20))
                    .offset(x: arrived ? 270 : -270)
                    .animation(.easeOut(duration: 0.66), value: arrived)
                    .keyframeAnimator(initialValue: 0.0, trigger: finishRevision) { view, x in
                        view.offset(x: x)
                    } keyframes: { _ in
                        LinearKeyframe(-540.0, duration: 0.001)
                        CubicKeyframe(0.0, duration: 0.62)
                    }
            }
        }
        .allowsHitTesting(false)
    }

    private var toggle: some View {
        Button { model.toggleFocusedTask() } label: {
            ZStack {
                Circle().fill(accent.opacity(checking ? 0.16 : 0.08)).frame(width: 40, height: 40)
                Circle().stroke(accent.opacity(0.16), lineWidth: 1).frame(width: 38, height: 38)
                Circle().trim(from: 0, to: complete || checking ? 1 : 0.77)
                    .stroke(AngularGradient(colors: [accent, light, accent], center: .center),
                            style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
                    .frame(width: 30, height: 30)
                    .rotationEffect(.degrees(complete ? 270 : checking ? 75 : -55))
                    .shadow(color: light.opacity(dark ? 0.52 : 0.24), radius: 4)
                Circle().fill(accentRamp).frame(width: 25, height: 25)
                    .scaleEffect(complete ? 1 : checking ? 0.5 : 0.32)
                if complete {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(dark ? theme.paper : .white)
                        .transition(reduced ? .identity : .scale.combined(with: .opacity))
                }
                if !reduced {
                    Circle().stroke(light, lineWidth: 1.3).frame(width: 36, height: 36)
                        .keyframeAnimator(initialValue: 1.0, trigger: finishRevision) { view, t in
                            view.scaleEffect(0.86 + t * 0.94).opacity((1 - t) * 0.9)
                        } keyframes: { _ in
                            LinearKeyframe(0.0, duration: 0.001)
                            CubicKeyframe(1.0, duration: 0.52)
                        }
                }
            }
            .scaleEffect(checking && !reduced ? 1.06 : 1)
            .frame(width: 42, height: 48).contentShape(Rectangle())
            .animation(motion, value: checking)
        }
        .onHover { checking = $0 }
        .disabled(model.isWriting || model.focusProblem != nil)
        .accessibilityLabel(complete ? "恢复为待办" : model.focusingStep ? "仅完成下一步" : "完成任务")
        .help(complete ? "恢复为待办（⌘Z）" : "标记完成（空格）")
    }

    @ViewBuilder
    private func details(_ entry: JournalEntry) -> some View {
        if let problem = model.focusProblem {
            Button(action: expand) {
                Label("记录有变动，展开核对", systemImage: "exclamationmark.triangle.fill")
                    .lineLimit(1).foregroundStyle(theme.danger)
            }.font(.system(size: 11.5, weight: .medium)).help(problem)
        } else {
            HStack(spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: complete ? "checkmark.circle.fill" : "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                    Text(model.isWriting ? "保存中" : model.focusingStep ? (complete ? "这步已完成" : "下一步") : (complete ? "已完成" : "专注中"))
                        .contentTransition(.opacity)
                }.foregroundStyle(accent).fixedSize()
                Capsule().fill(theme.muted.opacity(0.34)).frame(width: 1, height: 10)
                if model.focusingStep {
                    Button(action: expand) {
                        Text(entry.text).lineLimit(1).frame(minHeight: 18).contentShape(Rectangle())
                    }.help("返回原任务 · " + entry.text)
                } else if let source = entry.source {
                    Button { openSource(entry) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "link").font(.system(size: 10))
                            Text(source.title).lineLimit(1)
                        }.frame(minHeight: 18).contentShape(Rectangle())
                    }
                    .help("回到便签「\(source.title)」")
                } else {
                    Button(action: expand) {
                        HStack(spacing: 4) {
                            Image(systemName: "calendar").font(.system(size: 10))
                            Text(entry.day == model.today ? "今天" : JournalDay.short(entry.day))
                        }.lineLimit(1).frame(minHeight: 18).contentShape(Rectangle())
                    }.help("回到任务日期")
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(theme.secondary)
        }
    }
}

private struct FocusDragSurface: NSViewRepresentable {
    let onDoubleClick: () -> Void
    let moveEnded: () -> Void
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.expand = onDoubleClick
        view.finished = moveEnded
    }
    final class DragView: NSView {
        var expand: (() -> Void)?
        var finished: (() -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { expand?(); return }
            window?.performDrag(with: event)
            finished?()
        }
    }
}
