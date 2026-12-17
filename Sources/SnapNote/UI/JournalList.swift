import SwiftUI
import SnapNoteCore

struct JournalList: View {
    @ObservedObject var model: JournalSession
    let compact: Bool
    let fontSize: CGFloat
    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var destination: JournalEntry?
    @State private var highlight: String?

    var body: some View {
        let groups = model.groups
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 1).id("top")
                    ForEach(groups) { group in
                        if model.page != .day { groupTitle(group) }
                        ForEach(group.entries) { entry in
                            JournalRow(entry: entry, model: model, compact: compact, fontSize: fontSize,
                                       highlighted: model.page == .day && (highlight == entry.id || model.editingID == entry.id)) {
                                destination = entry
                                model.show(.day, on: entry.day)
                            }
                            .id(entry.id)
                        }
                    }
                    Color.clear.frame(height: 8).id("end")
                }
                .padding(.horizontal, compact ? 15 : 20)
                .padding(.top, compact ? 4 : 7)
            }
            .overlay {
                if groups.isEmpty {
                    if model.isLoading {
                        ProgressView().controlSize(.small)
                    } else if model.problem == nil {
                        emptyState
                    }
                }
            }
            .onChange(of: model.appendRevision) { _, _ in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: model.day) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.page) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.query) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.requestedEntryID, initial: true) { _, id in
                guard let id, let entry = model.entries.first(where: { $0.id == id }) else { return }
                destination = entry
            }
            .task(id: model.isLoading ? nil : destination) {
                guard !model.isLoading, let entry = destination else { return }
                defer { if !Task.isCancelled { destination = nil } }
                guard model.entries.contains(entry) else { return }
                highlight = entry.id
                proxy.scrollTo(entry.id, anchor: .center)
                if model.requestedEntryID == entry.id { model.didRevealEntry() }
                try? await Task.sleep(for: .seconds(1.4))
                if !Task.isCancelled {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { highlight = nil }
                }
            }
            .onChange(of: model.isLoading) { _, loading in
                if loading && highlight != nil { highlight = nil; destination = nil }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupTitle(_ group: JournalGroup) -> some View {
        let name = group.id == model.today ? "今天" : JournalDay.short(group.id)
        return Button { model.show(.day, on: group.id) } label: {
            HStack(spacing: 6) {
                Text(name).fontWeight(.semibold)
                Text(String(group.entries.count)).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(theme.muted)
            .font(.system(size: 12))
            .padding(.top, compact ? 6 : 10).padding(.bottom, 5)
            .contentShape(Rectangle())
        }
        .help("打开 \(group.id) 的日记")
    }

    private var emptyState: some View {
        let day = model.page == .day
        let review = model.page == .review
        let icon = day ? "pencil.and.outline" : review ? "checkmark.seal.fill" : "magnifyingglass"
        let title = day ? (model.day == model.today ? "今天，从一条记录开始" : "这一天还没有记录")
            : review ? "没有待回顾的任务" : "没有找到匹配的记录"
        return VStack(spacing: compact ? 5 : 10) {
            if !compact {
                Image(systemName: icon)
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(theme.journalGradient)
                    .frame(width: 52, height: 52)
                    .background(theme.selection, in: Circle())
            }
            Text(title).font(.system(size: compact ? 14 : 16, weight: .semibold))
            Text(day ? "选一种类型，输入后按回车" : review ? "已安排到未来的任务会在当天出现" : "试试其他关键词或日期")
                .font(.system(size: 12.5)).foregroundStyle(theme.muted)
            if day && !compact {
                HStack(spacing: 14) {
                    ForEach([".  任务", "o  事件", "-  笔记"], id: \.self) { text in
                        Text(text).font(.system(size: 12, weight: .medium, design: .monospaced))
                    }
                }.foregroundStyle(theme.secondary).padding(.top, 4)
            }
        }.multilineTextAlignment(.center).allowsHitTesting(false)
    }
}

private struct JournalRow: View {
    let entry: JournalEntry
    @ObservedObject var model: JournalSession
    let compact: Bool
    let fontSize: CGFloat
    let highlighted: Bool
    let reveal: () -> Void
    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var uiState: PanelUIState
    @EnvironmentObject private var drag: JournalDrag
    @State private var hovered = false

    private var isReview: Bool { model.page == .review }
    private var marked: Bool { [.done, .cancelled, .migrated].contains(entry.kind) }
    private var canToggle: Bool { [.task, .done, .cancelled].contains(entry.kind) }
    private var tomorrow: String { JournalDay.adding(1, to: model.today) }
    private var symbolColor: Color {
        switch entry.kind {
        case .event: theme.eventColor
        case .note, .cancelled: theme.muted
        default: theme.accent
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 6 : 9) {
            grip
                .padding(.leading, -7)
                .padding(.trailing, compact ? -6 : -9)
            let symbol = Image(systemName: entry.kind.icon)
                .font(.system(size: entry.kind == .task ? 9 : entry.kind == .event ? 12 : 15, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 22, height: 24).contentShape(Rectangle())
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            if canToggle {
                Button { model.setStatus(entry, entry.kind == .task ? .done : .task) } label: { symbol }
                    .help(entry.kind == .task ? "标记完成" : "恢复为待办")
                    .accessibilityLabel(entry.kind == .task ? "完成任务" : "恢复为待办")
            } else {
                symbol.accessibilityLabel(entry.kind.label).help(entry.kind.label)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: compact ? 6 : 9) {
                    entryTitle
                    if entry.kind == .task && model.page == .day {
                        let focused = model.isFocused(entry)
                        Button { uiState.toggleFocusTask(entry) } label: {
                            Image(systemName: focused ? "waveform" : "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(focused ? theme.onAccent : (hovered ? theme.accent : theme.secondary))
                                .frame(width: 24, height: 24)
                                .background(focused ? theme.accent : (hovered ? theme.selection : theme.hoverFill), in: Circle())
                        }
                        .buttonStyle(SubtleChromeButtonStyle(active: focused, shape: .circle))
                        .disabled(model.isLoading)
                        .accessibilityLabel(focused ? "移出专注胶囊" : "加入专注胶囊")
                        .help(focused ? "正在专注胶囊中 · 点击移出" : "加入专注胶囊（最多并行 \(JournalSession.maxFocusedItems) 项）")
                    }
                    if entry.kind == .task || (model.page == .day && entry.kind != .migrated) { actions }
                }

                if let step = entry.step {
                    JournalStepRow(model: model, entry: entry, title: step)
                }
                if let source = entry.source {
                    let title = source.title.isEmpty ? source.filename : source.title
                    Button { uiState.revealSource(entry) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "note.text")
                            Text(title).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.accent)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .help("回到普通便签「\(title)」")
                    .accessibilityLabel("回到原便签，\(title)")
                }
                if let target = entry.linkedDay {
                    Button { model.show(.day, on: target) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: entry.kind == .migrated ? "arrow.up.right" : "arrow.down.left")
                            Text((entry.kind == .migrated ? "移至 " : "来自 ") + JournalDay.short(target))
                        }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(theme.accent)
                    }
                } else if entry.kind == .cancelled {
                    Text("已放弃 · 点击 × 恢复").font(.system(size: 11.5)).foregroundStyle(theme.muted)
                }
                if isReview { reviewActions }
            }
        }
        .padding(.vertical, compact ? 5 : 8)
        .padding(.horizontal, 5)
        .background(highlighted ? theme.selection : hovered ? theme.ink.opacity(0.045) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, -5)
        .opacity(drag.item?.id == entry.id ? 0.42 : 1)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: entry.kind)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: drag.item?.id == entry.id)
        .disabled(model.isWriting)
    }

    private var grip: some View {
        ZStack {
            if entry.kind == .task {
                VStack(spacing: 2.5) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 2.5) {
                            Circle().frame(width: 2.4, height: 2.4)
                            Circle().frame(width: 2.4, height: 2.4)
                        }
                    }
                }
                .foregroundStyle(hovered ? theme.accent : theme.muted.opacity(0.60))
                .allowsHitTesting(false)
                JournalDragHandle(entry: entry, model: model, uiState: uiState,
                                  drag: drag, theme: theme, reduceMotion: reduceMotion)
            }
        }
        .frame(width: 19, height: 24)
        .accessibilityHidden(true)
    }

    private var entryTitle: some View {
        Button {
            if model.page != .day { reveal() }
            else if let target = entry.linkedDay, entry.kind == .migrated { model.show(.day, on: target) }
            else { model.beginEditing(entry) }
        } label: {
            JournalEntryText(text: entry.text, marked: marked)
                .font(.system(size: fontSize))
                .foregroundStyle(marked ? theme.muted : theme.ink)
                .strikethrough(entry.kind == .done || entry.kind == .cancelled, color: theme.muted.opacity(0.75))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
        }
        .help(model.page == .day && !marked ? "编辑记录" : "查看记录")
    }

    private var actions: some View {
        Menu {
            if entry.kind == .task {
                let focused = model.isFocused(entry)
                if focused {
                    Button("移出专注胶囊", systemImage: "minus.circle") {
                        uiState.toggleFocusTask(entry)
                    }
                } else {
                    let countHint = model.focusedItems.isEmpty ? "" : " (\(model.focusedItems.count)/\(JournalSession.maxFocusedItems))"
                    Button((entry.step != nil && !entry.stepDone ? "专注下一步" : "加入专注胶囊") + countHint,
                           systemImage: "rectangle.compress.vertical") { uiState.focusTask(entry) }
                }
                Button(entry.step == nil ? "拆出下一步…" : "编辑下一步…",
                       systemImage: "arrow.triangle.branch") { model.startStep(entry) }
                Button("改期…", systemImage: "calendar") { model.pickDate(for: entry) }
                if entry.day != tomorrow { Button("移至明天") { model.move(entry, to: tomorrow) } }
                Divider()
            }
            let tags = RapidInput.tags(in: entry.text)
            if !tags.isEmpty {
                ForEach(tags, id: \.self) { tag in
                    Button("搜索 " + tag, systemImage: "number") {
                        model.show(.search)
                        model.query = tag
                    }
                }
            }
            if model.page == .day { Button("编辑记录") { model.beginEditing(entry) } }
            if entry.kind == .task {
                Button("标记完成") { model.setStatus(entry, .done) }
                Button("放弃任务") { model.setStatus(entry, .cancelled) }
            }
            if entry.kind == .done || entry.kind == .cancelled {
                Button("恢复为待办") { model.setStatus(entry, .task) }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12.5, weight: .medium))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .tint(hovered ? theme.accent : theme.muted)
        .frame(width: 24, height: 24)
        .accessibilityLabel(entry.kind == .task ? "任务操作，改期或只看这件" : "记录操作")
        .help(entry.kind == .task ? "只看这件、改期等操作" : "记录操作")
    }

    private var reviewActions: some View {
        HStack(spacing: compact ? 5 : 7) {
            action("完成", icon: "checkmark", primary: true) { model.setStatus(entry, .done) }
            action("明天", icon: "arrow.right") { model.move(entry, to: tomorrow) }
            action("改期", icon: "calendar") { model.pickDate(for: entry) }
            action("放弃", icon: "xmark") { model.setStatus(entry, .cancelled) }
        }
    }

    private func action(_ title: String, icon: String, primary: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, compact ? 6 : 9)
            .frame(height: compact ? 24 : 26)
            .foregroundStyle(primary ? theme.onAccent : theme.secondary)
            .background(primary ? theme.accent : theme.ink.opacity(0.065), in: Capsule())
        }
        .help(title == "明天" ? "移至明天" : title == "改期" ? "安排日期" : title)
    }
}
