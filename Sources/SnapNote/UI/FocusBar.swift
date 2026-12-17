import AppKit
import SwiftUI
import SnapNoteCore

/// An independent persistent desktop surface holding 1–3 parallel focus tasks.
/// Coexists seamlessly with the main Notes/Journal floating panel.
struct FocusBar: View {
    @ObservedObject var model: JournalSession
    @ObservedObject var settings: AppSettings
    let openInJournal: (JournalEntry) -> Void
    let openNotes: () -> Void
    let openSource: (JournalEntry) -> Void
    let removeTask: (String) -> Void
    let clearAll: () -> Void
    let heightChanged: (CGFloat, Bool) -> Void
    let moveEnded: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var hovering = false
    @State private var checking = false
    @State private var arrived = false
    @State private var finishRevision = 0
    @State private var queueExpanded = false
    @State private var lastVisible: FocusedTaskItem?

    private var theme: NoteTheme { settings.appearanceMode.theme(systemIsDark: scheme == .dark) }
    private var dark: Bool { theme == .graphite }

    private var activeItem: FocusedTaskItem? { model.activeFocusedItem ?? lastVisible }
    private var otherItems: [FocusedTaskItem] {
        guard let active = model.activeFocusedItem else { return [] }
        return model.focusedItems.filter { $0.id != active.id }
    }
    private var complete: Bool { activeItem?.isCompleted ?? false }
    private var accent: Color { complete ? (dark ? Color.mint : Color(red: 0.08, green: 0.48, blue: 0.38)) : theme.accent }
    private var light: Color { complete ? .mint : theme.journalGlow }
    private var accentRamp: LinearGradient {
        LinearGradient(colors: [accent, light], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }
    private var motion: Animation? { reduced ? nil : .spring(duration: 0.28, bounce: 0.14) }

    private var desiredHeight: CGFloat {
        guard queueExpanded && !otherItems.isEmpty else { return FocusPlacement.size.height }
        return FocusPlacement.size.height + 1 + CGFloat(otherItems.count) * 42 + 32
    }

    var body: some View {
        ZStack {
            if let item = activeItem {
                surface
                VStack(spacing: 0) {
                    primaryRow(item)
                        .frame(height: FocusPlacement.size.height)

                    if queueExpanded && !otherItems.isEmpty {
                        theme.line.frame(height: 0.6).padding(.horizontal, 14)
                        VStack(spacing: 2) {
                            ForEach(otherItems) { secondary in
                                secondaryRow(secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 4)

                        queueFooter
                            .frame(height: 28)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 2)
                    }
                }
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(FocusDragSurface(
            onDoubleClick: { if let e = activeItem?.entry { openInJournal(e) } },
            moveEnded: moveEnded
        ))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [light.opacity(dark ? 0.68 : 0.52),
                theme.ink.opacity(0.09), accent.opacity(hovering ? 0.55 : 0.25)],
                startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .contextMenu {
            Button("打开便签记一笔 (⌥⇧N)") { openNotes() }
            if let entry = activeItem?.entry {
                Button("在日记中查看当前任务") { openInJournal(entry) }
            }
            if model.focusedItems.count > 1 {
                Button(queueExpanded ? "收起并行任务列表" : "展开并行任务列表 (\(model.focusedItems.count))") {
                    queueExpanded.toggle()
                }
            }
            Divider()
            if let item = activeItem {
                Button("移出当前任务 (⌘W)") { removeTask(item.id) }
            }
            if model.focusedItems.count > 1 {
                Button("清空全部专注 (⇧⌘W)", role: .destructive) { clearAll() }
            }
        }
        .environment(\.noteTheme, theme)
        .onHover { hovering = $0 }
        .onAppear {
            arrived = true
            heightChanged(desiredHeight, queueExpanded)
        }
        .onChange(of: model.activeFocusedItem, initial: true) { _, item in
            if let item { lastVisible = item }
        }
        .onChange(of: model.focusedItems.count) { _, count in
            if count <= 1 && queueExpanded {
                queueExpanded = false
            }
            heightChanged(desiredHeight, queueExpanded)
        }
        .onChange(of: queueExpanded) { _, expanded in
            heightChanged(desiredHeight, expanded)
        }
        .onChange(of: complete) { _, now in
            guard now, !reduced else { return }
            finishRevision += 1
        }
        .animation(motion, value: hovering)
        .animation(motion, value: complete)
        .animation(motion, value: queueExpanded)
        .buttonStyle(.plain)
    }

    private func primaryRow(_ item: FocusedTaskItem) -> some View {
        let entry = item.entry
        return HStack(spacing: 10) {
            toggle(item)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.focusingStep ? (entry.step ?? entry.text) : entry.text)
                    .font(.system(size: min(16.5, max(14, settings.fontSize)), weight: .semibold))
                    .lineLimit(2).truncationMode(.tail)
                    .foregroundStyle(complete ? theme.secondary : theme.ink)
                    .strikethrough(complete, color: accent)
                    .help(entry.text)
                    .allowsHitTesting(false)
                details(item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                if hovering {
                    Button(action: openNotes) {
                        Image(systemName: "note.text")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.secondary)
                            .frame(width: 26, height: 26)
                            .background(theme.hoverFill, in: Circle())
                    }
                    .buttonStyle(SubtleChromeButtonStyle(shape: .circle))
                    .help("打开便签记一笔 (⌥⇧N)")
                    .accessibilityLabel("打开便签")
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                Button { openInJournal(entry) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(hovering ? accent : theme.secondary)
                        .frame(width: hovering ? 26 : 30, height: hovering ? 26 : 30)
                        .background(accent.opacity(hovering ? 0.13 : 0.075), in: Circle())
                }
                .buttonStyle(SubtleChromeButtonStyle(shape: .circle))
                .help("在日记中查看（不退出专注）")
                .accessibilityLabel("在日记中查看此任务")

                if hovering {
                    Button { removeTask(item.id) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.secondary)
                            .frame(width: 26, height: 26)
                            .background(theme.hoverFill, in: Circle())
                    }
                    .buttonStyle(SubtleChromeButtonStyle(shape: .circle))
                    .help(model.focusedItems.count > 1 ? "移出当前任务 (⌘W)" : "收起专注胶囊 (⌘W)")
                    .accessibilityLabel("移出专注")
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 4)
        .background(FocusDragSurface(
            onDoubleClick: { openInJournal(entry) },
            moveEnded: moveEnded
        ))
    }

    private func secondaryRow(_ item: FocusedTaskItem) -> some View {
        let entry = item.entry
        let done = item.isCompleted
        let title = item.focusingStep ? (entry.step ?? entry.text) : entry.text
        return HStack(spacing: 8) {
            Button { model.toggleFocusedTask(id: item.id) } label: {
                ZStack {
                    Circle()
                        .stroke(done ? accent : theme.checkbox, lineWidth: 1.4)
                        .frame(width: 17, height: 17)
                    if done {
                        Circle().fill(accent).frame(width: 17, height: 17)
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(dark ? theme.paper : .white)
                    }
                }
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
            }
            .disabled(model.isWriting || item.problem != nil)
            .help(done ? "恢复为待办" : "标记完成")

            Button {
                model.selectFocusedTask(id: item.id)
            } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(done ? theme.muted : theme.ink)
                        .strikethrough(done, color: theme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(entry.day == model.today ? "今天" : JournalDay.short(entry.day))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.muted)
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .help("切换为主专注任务")

            Button { removeTask(item.id) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(SubtleChromeButtonStyle(shape: .circle))
            .help("移出专注队列")
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .background(theme.ink.opacity(dark ? 0.045 : 0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var queueFooter: some View {
        HStack(spacing: 6) {
            Text("⌥⇧N 便签 · Tab 切换")
                .font(.system(size: 11))
                .foregroundStyle(theme.muted)
            Spacer()
            Button("清空全部") { clearAll() }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(5)))
                .help("清空全部专注任务 (⇧⌘W)")
        }
    }

    private var surface: some View {
        ZStack {
            if !opaque { Rectangle().fill(.ultraThinMaterial) }
            theme.paper.opacity(opaque ? 1 : (dark ? 0.90 : 0.93))
            RadialGradient(colors: [light.opacity(hovering ? 0.22 : 0.13), .clear],
                           center: UnitPoint(x: 0.08, y: 0.18), startRadius: 0, endRadius: 137)
            RadialGradient(colors: [accent.opacity(dark ? 0.11 : 0.065), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 95)
            if !reduced {
                Rectangle().fill(LinearGradient(colors: [.clear, light.opacity(0.14), .clear],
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

    private func toggle(_ item: FocusedTaskItem) -> some View {
        Button { model.toggleFocusedTask(id: item.id) } label: {
            ZStack {
                Circle().fill(accent.opacity(checking ? 0.16 : 0.08)).frame(width: 40, height: 40)
                Circle().stroke(accent.opacity(0.16), lineWidth: 1).frame(width: 38, height: 38)
                Circle().trim(from: 0, to: complete || checking ? 1 : 0.77)
                    .stroke(AngularGradient(colors: [accent, light, accent], center: .center),
                            style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
                    .frame(width: 30, height: 30)
                    .rotationEffect(.degrees(complete ? 270 : checking ? 75 : -55))
                    .shadow(color: light.opacity(dark ? 0.45 : 0.20), radius: 3)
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
        .disabled(model.isWriting || item.problem != nil)
        .accessibilityLabel(complete ? "恢复为待办" : item.focusingStep ? "仅完成下一步" : "完成任务")
        .help(complete ? "恢复为待办（⌘Z）" : "标记完成（空格）")
    }

    @ViewBuilder
    private func details(_ item: FocusedTaskItem) -> some View {
        let entry = item.entry
        if let problem = item.problem {
            Button { openInJournal(entry) } label: {
                Label("记录有变动，查看核对", systemImage: "exclamationmark.triangle.fill")
                    .lineLimit(1).foregroundStyle(theme.danger)
            }.font(.system(size: 11.5, weight: .medium)).help(problem)
        } else {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: complete ? "checkmark.circle.fill" : "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                    Text(model.isWriting ? "保存中" : item.focusingStep ? (complete ? "这步已完成" : "下一步") : (complete ? "已完成" : "专注中"))
                        .contentTransition(.opacity)
                }.foregroundStyle(accent).fixedSize()

                Capsule().fill(theme.muted.opacity(0.34)).frame(width: 1, height: 10)

                if item.focusingStep {
                    Button { openInJournal(entry) } label: {
                        Text(entry.text).lineLimit(1).frame(minHeight: 18).contentShape(Rectangle())
                    }.help("查看原任务 · " + entry.text)
                } else if let source = entry.source {
                    Button { openSource(entry) } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "link").font(.system(size: 10))
                            Text(source.title).lineLimit(1)
                        }.frame(minHeight: 18).contentShape(Rectangle())
                    }
                    .help("打开原便签「\(source.title)」（保持专注胶囊）")
                } else {
                    Button { openInJournal(entry) } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "calendar").font(.system(size: 10))
                            Text(entry.day == model.today ? "今天" : JournalDay.short(entry.day))
                        }.frame(minHeight: 18).contentShape(Rectangle())
                    }.help("在日记中查看")
                }

                if model.focusedItems.count > 1 {
                    Button { queueExpanded.toggle() } label: {
                        HStack(spacing: 3) {
                            Text("\(model.activeFocusIndex + 1)/\(model.focusedItems.count)")
                                .monospacedDigit()
                            Image(systemName: queueExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.selection, in: Capsule())
                    }
                    .fixedSize()
                    .help(queueExpanded ? "收起并行任务" : "展开查看 \(model.focusedItems.count) 项并行任务（Tab 切换）")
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
