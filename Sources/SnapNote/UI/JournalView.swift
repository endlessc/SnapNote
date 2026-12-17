import AppKit
import SwiftUI
import SnapNoteCore

extension NoteTheme {
    /// Soft, harmonized tonal companion for Journal accents (avoids clashing neon hues against calm paper themes).
    var journalGlow: Color {
        switch self {
        case .cream: Color(red: 0.80, green: 0.49, blue: 0.27)
        case .fog: Color(red: 0.27, green: 0.54, blue: 0.82)
        case .graphite: Color(red: 0.34, green: 0.76, blue: 0.72)
        }
    }

    var journalGradient: LinearGradient {
        LinearGradient(colors: [accent, journalGlow], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var eventColor: Color {
        switch self {
        case .cream: Color(red: 0.08, green: 0.45, blue: 0.45)
        case .fog: Color(red: 0.49, green: 0.32, blue: 0.73)
        case .graphite: Color(red: 0.64, green: 0.74, blue: 1.0)
        }
    }
}

extension JournalKind {
    var label: String {
        switch self {
        case .task: "任务"
        case .event: "事件"
        case .note: "笔记"
        case .done: "已完成"
        case .migrated: "已迁移"
        case .cancelled: "已放弃"
        }
    }

    var icon: String {
        switch self {
        case .task: "circle.fill"
        case .event: "circle"
        case .note: "minus"
        case .done: "checkmark.circle.fill"
        case .migrated: "arrow.turn.down.right"
        case .cancelled: "xmark"
        }
    }
}

extension JournalDay {
    static func short(_ key: String) -> String {
        guard let date = date(key) else { return key }
        let calendar = Self.calendar
        let value = "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日"
        return key.prefix(4) == today.prefix(4) ? value : String(key.prefix(4)) + "年" + value
    }

    static func weekday(_ date: Date) -> String {
        ["日","一","二","三","四","五","六"][calendar.component(.weekday, from: date) - 1]
    }
}

struct JournalView: View {
    @ObservedObject var model: JournalSession
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiState: PanelUIState
    let onTogglePin: () -> Void
    let openNote: (NoteItem) -> Void

    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var drag = JournalDrag()
    @Namespace private var selection
    @FocusState private var focused: Field?
    private enum Field { case composer, search }

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.23) }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 435 || geometry.size.width < 365
            let inset: CGFloat = NoteChrome.horizontalInset(compact: compact)
            ZStack {
                theme.paper
                RadialGradient(colors: [theme.journalGlow.opacity(theme == .graphite ? 0.08 : 0.09), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: geometry.size.width * 0.78)
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    toolbar(compact: compact, inset: inset)
                    if model.page == .search {
                        searchField.padding(.top, 8).padding(.bottom, 6)
                            .opacity(drag.item == nil ? 1 : 0)
                            .overlay {
                                if drag.item != nil { JournalWeekStrip(model: model, temporary: true) }
                            }
                            .padding(.horizontal, inset)
                    } else {
                        JournalHeading(model: model, compact: compact)
                            .padding(.horizontal, inset)
                            .padding(.top, compact ? 2 : 4)
                    }
                    if let error = model.problem {
                        HStack(spacing: 7) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(error).lineLimit(3).help(error)
                            Spacer(minLength: 2)
                            Button("刷新") { model.reload() }.fontWeight(.semibold)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(theme.danger)
                        .padding(.horizontal, inset)
                        .padding(.vertical, 7)
                        .background(theme.danger.opacity(0.08))
                    }
                    JournalList(model: model, compact: compact, fontSize: settings.fontSize)
                        .overlay(alignment: .bottom) { confirmation }
                    if let entry = model.stepPrompt, drag.item == nil {
                        JournalStepSuggestion(model: model, entry: entry, compact: compact)
                            .padding(.horizontal, compact ? 10 : 14)
                            .padding(.bottom, model.page == .day ? 4 : 12)
                            .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.985)))
                    }
                    if model.page == .day {
                        composer(compact: compact)
                            .padding(.horizontal, compact ? 10 : 14)
                            .padding(.top, 4)
                            .padding(.bottom, compact ? 10 : 14)
                    }
                }
                .disabled(model.pickingDate || model.stepEditor != nil)
                .accessibilityHidden(model.pickingDate || model.stepEditor != nil)
                if drag.item != nil {
                    RoundedRectangle(cornerRadius: NoteTheme.cornerRadius - 3, style: .continuous)
                        .strokeBorder(theme.accent.opacity(drag.target == .focus ? 0.85 : 0.4),
                                      style: StrokeStyle(lineWidth: 1.5, dash: drag.target == .focus ? [] : [5, 5]))
                        .padding(4)
                        .allowsHitTesting(false)
                }
                if let task = model.stepEditor {
                    JournalStepEditor(model: model, entry: task)
                        .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.98)))
                } else if model.pickingDate {
                    JournalDatePicker(initial: JournalDay.date(model.moving == nil ? model.day : model.today) ?? Date(),
                                      excluding: model.moving?.day, markedDays: model.days,
                                      onSelect: model.selectDate, onCancel: model.cancelPicker)
                        .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.975)))
                }
            }
            .animation(motion, value: model.pickingDate)
            .animation(motion, value: model.stepEditor?.id)
            .animation(motion, value: model.stepPrompt?.id)
            .animation(motion, value: model.page)
            .animation(motion, value: model.message)
            .buttonStyle(.plain)
        }
        .environmentObject(drag)
        .environmentObject(uiState)
        .onDisappear { drag.cancel() }
        .onChange(of: settings.currentDirectoryKey) { _, _ in
            drag.cancel()
            model.connect(to: settings.storageDirectoryURL)
        }
        .onChange(of: model.focusRevision, initial: true) { _, _ in drag.cancel(); requestFocus() }
        .onChange(of: model.pickingDate) { _, _ in drag.cancel(); requestFocus() }
        .onChange(of: model.isLoading) { _, loading in if loading { drag.cancel() } }
        .onChange(of: model.isWriting) { _, writing in
            if writing { drag.cancel() } else { requestFocus() }
        }
        .onChange(of: uiState.isSettingsOpen) { _, _ in drag.cancel(); requestFocus() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.checkDay() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in model.checkDay() }
    }

    // Anchor to the list so a new preview or a longer composer never obscures the link.
    @ViewBuilder private var confirmation: some View {
        if let message = model.message, !model.pickingDate, model.stepEditor == nil, drag.item == nil {
            HStack(spacing: 12) {
                Text(message)
                if let target = model.messageDay {
                    Button("查看") { model.show(.day, on: target) }
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(theme.paper.opacity(0.18), in: Capsule())
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .foregroundStyle(theme.paper)
            .background(theme.ink, in: Capsule())
            .padding(.bottom, 10)
            .allowsHitTesting(model.messageDay != nil)
            .transition(.opacity)
        }
    }

    private func requestFocus() {
        if model.pickingDate || model.stepEditor != nil || uiState.isSettingsOpen || !uiState.isJournalOpen { focused = nil; return }
        switch model.page {
        case .day:
            let restoring = focused != .composer && !model.isEditing && !model.text.isEmpty
            focused = .composer
            if restoring {
                // A native field selects all on refocus. Resume an unfinished draft at its
                // end without touching an active IME, a manual selection, or another field.
                DispatchQueue.main.async {
                    guard focused == .composer, !model.isEditing, model.stepEditor == nil,
                          let field = uiState.owner?.panel.firstResponder as? NSTextView,
                          field.isFieldEditor, !field.hasMarkedText(), field.string == model.text,
                          field.selectedRange() == NSRange(location: 0, length: field.string.utf16.count)
                    else { return }
                    field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
                }
            }
        case .search: focused = .search
        case .review: focused = nil
        }
    }

    private func toolbar(compact: Bool, inset: CGFloat) -> some View {
        HStack(spacing: model.canUndoMove ? 2 : compact ? 3 : 5) {
            Button { uiState.closeJournal() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 11.5, weight: .semibold))
                    Text("便签").font(.system(size: 12.5, weight: .medium))
                }
                .padding(.horizontal, 7)
                .frame(height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(7)))
            .help("返回普通便签 (⌘T / ⌘[)")

            Spacer(minLength: 2)

            HStack(spacing: 1) {
                tab(.day, title: "日记", symbol: "calendar", compact: compact)
                tab(.review, title: "回顾", symbol: "checklist", compact: compact)
            }
            .padding(3)
            .background(theme.ink.opacity(0.055), in: Capsule())

            Spacer(minLength: 2)

            if model.canUndoMove {
                Button { model.undoLastMove() } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(7)))
                .help("撤销上次改期")
                .accessibilityLabel("撤销上次改期")
            }

            Button { model.show(model.page == .search ? .day : .search) } label: {
                Image(systemName: model.page == .search ? "xmark" : "magnifyingglass")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(active: model.page == .search, shape: .rounded(7)))
            .help("搜索全部日记 (⌘K)")
            .accessibilityLabel("搜索日记")

            Button(action: onTogglePin) {
                Image(systemName: uiState.isWindowPinned ? "pin.fill" : "pin")
                    .font(.system(size: 13.5, weight: .medium))
                    .rotationEffect(.degrees(28))
                    .foregroundStyle(uiState.isWindowPinned ? theme.accent : theme.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(active: uiState.isWindowPinned, shape: .circle))
            .help(uiState.isWindowPinned ? "取消固定窗口 (⇧⌘P)" : "固定窗口 (⇧⌘P)")
            .accessibilityLabel(uiState.isWindowPinned ? "取消固定窗口" : "固定窗口")

            journalMenu
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(theme.secondary)
        .lineLimit(1)
        .padding(.leading, inset - 6)
        .padding(.trailing, inset - 4)
        .frame(height: NoteChrome.headerHeight(compact: compact))
        .background(WindowDragArea())
        .overlay(alignment: .bottom) {
            theme.line.frame(height: 0.6)
        }
    }

    private func tab(_ page: JournalPage, title: String, symbol: String, compact: Bool) -> some View {
        let active = page == model.page
        return Button { model.show(page) } label: {
            HStack(spacing: 4) {
                if !compact { Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)) }
                Text(title).font(.system(size: 12.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? theme.ink : theme.secondary)
            .padding(.horizontal, compact ? 11 : 12)
            .frame(height: 25)
            .background {
                if active {
                    Capsule().fill(theme == .graphite ? theme.ink.opacity(0.12) : theme.paper)
                        .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "page", in: selection)
                }
            }.contentShape(Capsule())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(page == .day ? "按日期记录 (⌘T 回到今天)" : "回顾今日及以前的任务 (⇧⌘M)")
    }

    private var journalMenu: some View {
        Menu {
            Button("回到今天 (⌘T)") { model.showToday() }
            Button("跳转日期…") { model.pickDate() }
            Button("刷新日记") { model.reload() }
            Toggle("识别日期、时间和标签", isOn: $settings.smartInput)
            if model.canUndoMove {
                Button("撤销上次改期") { model.undoLastMove() }
            }
            Divider()
            if let url = model.fileURL, !model.markdown.isEmpty {
                Button("在 Obsidian 中打开当天记录") {
                    openNote(NoteItem(filename: url.lastPathComponent, url: url, content: model.markdown, modifiedAt: Date()))
                }
                Button("在 Finder 中定位当天记录") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("复制当天 Markdown (⇧⌘C)") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.markdown, forType: .string)
                    uiState.showToast("已复制当天记录")
                }
                Divider()
            }
            Button(uiState.isWindowPinned ? "取消固定窗口" : "固定窗口", action: onTogglePin)
            Button("偏好设置… (⌘,)") { uiState.isSettingsOpen = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28, height: 28)
        .tint(theme.secondary).accessibilityLabel("更多日记操作")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.muted)
            TextField("搜索日期或内容", text: $model.query)
                .textFieldStyle(.plain).focused($focused, equals: .search)
            if !model.query.isEmpty {
                Button { model.query = ""; focused = .search } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(theme.muted)
                }.accessibilityLabel("清除搜索")
            }
            Button { uiState.searchNotes(model.query) } label: {
                Label("便签", systemImage: "note.text")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.accent).fixedSize().frame(height: 26)
            }.help("用相同关键词搜索普通便签")
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12).frame(height: 37)
        .background(theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
    }

    private func composer(compact: Bool) -> some View {
        let ready = model.input != nil
        let shape = RoundedRectangle(cornerRadius: compact ? 14 : 17, style: .continuous)
        return VStack(spacing: compact ? 6 : 9) {
            if model.isEditing {
                HStack(spacing: 6) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("正在编辑已有记录")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer(minLength: 4)
                    Button("Esc 取消") { model.cancelEditing() }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.secondary)
                        .disabled(model.isWriting)
                }
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(theme.selection, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            HStack(spacing: 6) {
                typeButton(.task, key: "1", mark: "●", compact: compact)
                typeButton(.event, key: "2", mark: "○", compact: compact)
                typeButton(.note, key: "3", mark: "—", compact: compact)
                Spacer(minLength: 0)
                if !model.isEditing && !compact {
                    Text("↩ 记录").font(.system(size: 11.5)).foregroundStyle(theme.muted)
                }
            }
            if model.smartPreview != nil || model.usingLiteralInput {
                JournalInputPreview(model: model, compact: compact)
                    .transition(.opacity)
            }
            HStack(spacing: 8) {
                // During IME composition the binding can still be empty. Let the field own its prompt.
                TextField("", text: $model.text, prompt: Text(placeholder).foregroundColor(theme.muted))
                    .textFieldStyle(.plain)
                    .font(.system(size: settings.fontSize))
                    .focused($focused, equals: .composer)
                    .accessibilityLabel(model.isEditing ? "编辑记录" : "快速记录")
                    .onSubmit { model.submit() }
                    .disabled(model.isWriting)
                Button { model.submit() } label: {
                    Image(systemName: model.isEditing ? "checkmark" : "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ready ? theme.onAccent : theme.accent)
                        .frame(width: compact ? 27 : 30, height: compact ? 27 : 30)
                        .background(ready ? theme.accent : theme.selection, in: Circle())
                        .shadow(color: theme.accent.opacity(ready ? 0.20 : 0), radius: 4, y: 2)
                }
                .disabled(!ready || model.isWriting)
                .accessibilityLabel(model.isEditing ? "保存修改" : "提交记录")
                .help("回车提交")
            }
        }
        .padding(.horizontal, compact ? 10 : 13)
        .padding(.vertical, compact ? 8 : 11)
        .background(theme.surfaceElevated, in: shape)
        .overlay(shape.strokeBorder(
            model.isEditing ? theme.accent.opacity(0.65) : (focused == .composer ? theme.accent.opacity(0.40) : theme.line),
            lineWidth: model.isEditing ? 1.3 : 1
        ))
        .shadow(color: theme.ink.opacity(theme == .graphite ? 0.14 : 0.05), radius: 8, y: 2)
        .animation(motion, value: focused)
        .animation(motion, value: model.isEditing)
        .animation(motion, value: model.smartPreview != nil || model.usingLiteralInput)
    }

    private var placeholder: String {
        switch model.kind {
        case .event: "记录一件发生的事…"
        case .note: "记下此刻的想法…"
        default: "接下来要做什么？"
        }
    }

    private func typeButton(_ kind: JournalKind, key: String, mark: String, compact: Bool) -> some View {
        let selected = model.input?.kind ?? model.kind
        let active = selected == kind || (kind == .task && [.done, .cancelled].contains(selected))
        let color = kind == .event ? theme.eventColor : (kind == .note ? theme.secondary : theme.accent)
        return Button { model.choose(kind) } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.icon)
                    .font(.system(size: kind == .task ? 7 : 10, weight: .bold))
                    .frame(width: 10)
                    .foregroundStyle(color)
                Text(kind.label).font(.system(size: 12, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? color : theme.secondary)
            .padding(.horizontal, compact ? 6 : 9)
            .frame(height: compact ? 22 : 24)
            .background {
                if active {
                    Capsule().fill(color.opacity(0.12))
                        .matchedGeometryEffect(id: "kind", in: selection)
                }
            }.contentShape(Capsule())
        }
        .help("\(kind.label)  ⌘\(key)  或输入“\(mark) ”")
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(model.isWriting)
        .animation(motion, value: selected)
    }
}
