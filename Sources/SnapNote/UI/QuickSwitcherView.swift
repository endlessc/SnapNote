import SwiftUI
import SnapNoteCore

struct QuickSwitcherView: View {
    @ObservedObject var noteStore: NoteStore
    @ObservedObject var settings: AppSettings
    let initialQuery: String
    let onSearchJournal: (String) -> Void
    let onSelect: (NoteItem) -> Void
    let onCreateNew: () -> Void
    let onTrashNote: (NoteItem) -> Void
    let onClose: () -> Void

    @Environment(\.noteTheme) private var theme
    @State private var query: String = ""
    @State private var cachedPinned: [NoteItem] = []
    @State private var cachedRecent: [NoteItem] = []
    @State private var cachedFlat: [NoteItem] = []
    @State private var selectedNoteId: String?
    @State private var hoveredNoteId: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 380 || geometry.size.height < 430
            let inset: CGFloat = NoteChrome.horizontalInset(compact: compact)

            VStack(spacing: 0) {
                searchHeader
                    .padding(.horizontal, inset)
                    .frame(height: NoteChrome.headerHeight(compact: compact))
                    .background(WindowDragArea())
                theme.line.frame(height: 0.6)

                if cachedFlat.isEmpty {
                    Text(query.isEmpty ? "还没有便签" : "没有找到匹配的便签")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    results(compact: compact, inset: inset)
                }

                footer(compact: compact)
                    .padding(.horizontal, inset)
                    .frame(height: 38)
                    .padding(.bottom, 5)
            }
        }
        .foregroundStyle(theme.ink)
        .background(theme.paper)
        .onAppear {
            query = initialQuery
            recomputeResults(preferActiveNote: true)
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            recomputeResults(preferActiveNote: false)
        }
        .onChange(of: noteStore.listDataVersion) { _, _ in
            recomputeResults(preferActiveNote: false)
        }
        .onChange(of: settings.pinnedFilenames) { _, _ in
            recomputeResults(preferActiveNote: false)
        }
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.return) {
            confirmSelection()
            return .handled
        }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "pP")) { press in
            guard press.modifiers == .command, let item = selectedItem else { return .ignored }
            settings.togglePin(filename: item.filename)
            return .handled
        }
        .onKeyPress(.delete) {
            guard NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  let item = selectedItem else { return .ignored }
            onTrashNote(item)
            return .handled
        }
    }

    private var selectedItem: NoteItem? {
        guard let selectedNoteId else { return nil }
        return cachedFlat.first(where: { $0.id == selectedNoteId })
    }

    private func recomputeResults(preferActiveNote: Bool) {
        let filtered = noteStore.filteredNotes(query: query)
        cachedPinned = filtered.pinned
        cachedRecent = filtered.recent
        cachedFlat = filtered.pinned + filtered.recent

        if preferActiveNote, let activeId = noteStore.activeNoteId, cachedFlat.contains(where: { $0.id == activeId }) {
            selectedNoteId = activeId
        } else if let current = selectedNoteId, cachedFlat.contains(where: { $0.id == current }) {
            selectedNoteId = current
        } else {
            selectedNoteId = cachedFlat.first?.id
        }
    }

    private func moveSelection(delta: Int) {
        guard !cachedFlat.isEmpty else { return }
        let currentIdx = cachedFlat.firstIndex(where: { $0.id == selectedNoteId }) ?? 0
        let nextIdx = min(max(0, currentIdx + delta), cachedFlat.count - 1)
        selectedNoteId = cachedFlat[nextIdx].id
    }

    private var searchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.secondary)
                .accessibilityHidden(true)

            TextField("", text: $query, prompt: Text("搜索标题或正文").foregroundColor(theme.muted))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .accessibilityLabel("搜索标题或正文")
                .focused($searchFocused)
                .onSubmit { confirmSelection() }

            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.muted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(SubtleChromeButtonStyle(shape: .circle))
                .accessibilityLabel("清除搜索")
                .help("清除搜索")
            }

            Button { onSearchJournal(query) } label: {
                Label("日记", systemImage: "calendar")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 26)
            }
            .buttonStyle(SubtleChromeButtonStyle(active: true, shape: .capsule))
            .help("用相同关键词搜索子弹笔记")

            Button(action: onClose) {
                Text("Esc")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(theme.muted.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(6)))
            .accessibilityLabel("关闭搜索")
            .help("关闭搜索 (Esc)")
        }
    }

    private func results(compact: Bool, inset: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    noteSection("置顶便签", items: cachedPinned, pinned: true, compact: compact)
                    noteSection("最近编辑", items: cachedRecent, pinned: false, compact: compact)
                }
                .padding(.horizontal, inset - 10)
                .padding(.bottom, 8)
            }
            .onChange(of: selectedNoteId, initial: true) { _, newId in
                if let newId {
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func noteSection(_ title: String, items: [NoteItem], pinned: Bool, compact: Bool) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.muted)
                .padding(.leading, 12)
                .padding(.top, compact ? 8 : 13)
                .padding(.bottom, compact ? 4 : 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                noteRow(item, pinned: pinned, compact: compact)
            }
        }
    }

    private func noteRow(_ item: NoteItem, pinned: Bool, compact: Bool) -> some View {
        let selected = item.id == selectedNoteId
        let current = item.id == noteStore.activeNoteId
        let hovered = item.id == hoveredNoteId
        let bookmarkAction = pinned ? "取消置顶" : "置顶此便签"
        let togglePin = { settings.togglePin(filename: item.filename) }
        let moveToTrash = { onTrashNote(item) }
        let rowShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return HStack(spacing: 6) {
            Button {
                onSelect(item)
            } label: {
                VStack(alignment: .leading, spacing: compact ? 3 : 4) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 14.5, weight: .medium))
                            .lineLimit(1)
                        if pinned {
                            Image(systemName: "bookmark.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .accessibilityLabel("已置顶")
                        }
                        if current && !selected {
                            Text("当前")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(theme.accent)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                        Spacer(minLength: 4)
                        if !hovered {
                            modifiedTime(item.modifiedAt)
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(theme.muted)
                                .fixedSize()
                                .accessibilityLabel(item.relativeModifiedString)
                        }
                    }
                    if !item.preview.isEmpty {
                        Text(item.preview)
                            .lineLimit(1)
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.secondary)
                    }
                }
                .padding(.vertical, compact ? 6 : 9)
                .padding(.leading, 12)
                .padding(.trailing, hovered ? 2 : 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(current ? "当前便签" : "")
            .accessibilityAction(named: Text(bookmarkAction), togglePin)
            .accessibilityAction(named: Text("移入废纸篓"), moveToTrash)

            if hovered {
                HStack(spacing: 8) {
                    rowAction(bookmarkAction, symbol: pinned ? "bookmark.slash" : "bookmark", color: theme.accent, action: togglePin)
                    rowAction("移入废纸篓", symbol: "trash", color: theme.danger, action: moveToTrash)
                }
                .padding(.trailing, 10)
            }
        }
        .background(
            selected ? theme.selection : (hovered ? theme.ink.opacity(0.045) : Color.clear),
            in: rowShape
        )
        .overlay(
            rowShape.strokeBorder(selected ? theme.accent.opacity(0.28) : Color.clear, lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            if selected {
                Capsule()
                    .fill(theme.accent)
                    .frame(width: 2.5, height: compact ? 18 : 22)
                    .padding(.leading, 3)
            }
        }
        .contentShape(Rectangle())
        .id(item.id)
        .onHover { hovering in
            hoveredNoteId = hovering ? item.id : (hoveredNoteId == item.id ? nil : hoveredNoteId)
        }
    }

    private func rowAction(_ label: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 25, height: 25)
                .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private func modifiedTime(_ date: Date) -> Text {
        let calendar = Calendar.current
        let format = Date.FormatStyle().locale(Locale(identifier: "zh_CN"))
        if calendar.isDateInToday(date) {
            return Text(date, format: format.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        if calendar.isDateInYesterday(date) {
            return Text("昨天")
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: Date()).day
        if let days, (2...6).contains(days) {
            return Text(date, format: format.weekday(.abbreviated))
        }
        return Text(date, format: format.month(.defaultDigits).day())
    }

    private func footer(compact: Bool) -> some View {
        HStack(spacing: 10) {
            if !cachedFlat.isEmpty {
                hint("↑↓", "选择")
                    .accessibilityLabel("用上下方向键选择便签")
                hint("↩", "打开")
                    .accessibilityLabel("用回车键打开便签")
                if !compact {
                    hint("⌘P", "置顶")
                        .accessibilityLabel("按 Command P 置顶选中便签")
                }
            }
            Spacer(minLength: 4)
            Button(action: onCreateNew) {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("新建便签")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 8)
                .frame(height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(7)))
            .help("新建便签 (⌘N)")
        }
    }

    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1.5)
                .background(theme.muted.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
            Text(title).font(.system(size: 11.5))
        }
        .foregroundStyle(theme.secondary)
        .accessibilityElement(children: .combine)
    }

    private func confirmSelection() {
        guard let item = selectedItem else { return }
        onSelect(item)
    }
}
