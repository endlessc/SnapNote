import SwiftUI
import AppKit
import SnapNoteCore

struct SnapNoteRootView: View {
    @ObservedObject var noteStore: NoteStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiState: PanelUIState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onTogglePinWindow: () -> Void
    let onHotkeyChanged: (HotKeyCombo) -> Bool
    let onOpenImagePreview: (URL) -> Void

    private var theme: NoteTheme {
        settings.appearanceMode.theme(systemIsDark: colorScheme == .dark)
    }

    private var activeNote: NoteItem? { noteStore.activeNote }
    private var isCurrentNotePinned: Bool {
        guard let filename = activeNote?.filename else { return false }
        return settings.isPinned(filename: filename)
    }

    private var headerDisplayTitle: String {
        guard let note = activeNote, !note.isEffectivelyEmpty else { return "搜索便签" }
        return note.title
    }

    private var hasActiveTitle: Bool {
        guard let note = activeNote else { return false }
        return !note.isEffectivelyEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NoteTheme.cornerRadius, style: .continuous)
        GeometryReader { proxy in
            let compact = proxy.size.width < 370 || proxy.size.height < 400
            ZStack {
                theme.paper
                VStack(spacing: 0) {
                    headerBar(compact: compact)
                    if let message = noteStore.conflictMessage { warning(message) }
                    editor(compact: compact)
                    footer(compact: compact)
                }
                // Keep the ordinary text view alive so its selection and undo stack survive.
                .opacity(uiState.isJournalOpen ? 0 : 1)
                .allowsHitTesting(!uiState.isJournalOpen && uiState.schedulingSource == nil)
                .accessibilityHidden(uiState.isJournalOpen || uiState.schedulingSource != nil)
                if uiState.isJournalOpen {
                    JournalView(model: uiState.journal, settings: settings, uiState: uiState,
                                onTogglePin: onTogglePinWindow, openNote: { noteStore.openInObsidian(note: $0) })
                        .transition(.opacity)
                }
                if uiState.isSwitcherOpen {
                    QuickSwitcherView(
                        noteStore: noteStore,
                        settings: settings,
                        initialQuery: uiState.switcherQuery,
                        onSearchJournal: { uiState.openJournal(search: $0) },
                        onSelect: { item in
                            noteStore.selectNote(id: item.id)
                            closeSwitcher()
                        },
                        onCreateNew: {
                            noteStore.createNewNote()
                            closeSwitcher()
                        },
                        onTrashNote: { item in
                            trashWithUndo(item)
                        },
                        onClose: closeSwitcher
                    )
                    .transition(.opacity)
                }
                if uiState.isSettingsOpen {
                    SettingsView(
                        noteStore: noteStore,
                        settings: settings,
                        uiState: uiState,
                        onHotkeyChanged: onHotkeyChanged,
                        onClose: {
                            uiState.isSettingsOpen = false
                            uiState.refocus()
                        }
                    )
                    .transition(.opacity)
                }
                if uiState.schedulingSource != nil {
                    JournalDatePicker(initial: Date(), excluding: nil, markedDays: [], schedulingNew: true,
                                      onSelect: uiState.confirmSelectionDate, onCancel: uiState.cancelSelectionDate)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = uiState.toastMessage {
                    HStack(spacing: 10) {
                        Text(toast)
                            .font(.system(size: 12, weight: .medium))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(theme.paper)
                        if let undoLabel = uiState.toastUndoLabel, let undoAction = uiState.toastUndoAction {
                            Button {
                                undoAction()
                                uiState.dismissToast()
                            } label: {
                                Text(undoLabel)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(theme.paper)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(theme.paper.opacity(0.22), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(theme.ink, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 44)
                    .allowsHitTesting(uiState.toastUndoAction != nil)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .foregroundStyle(theme.ink)
        .tint(theme.accent)
        .environment(\.noteTheme, theme)
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.line, lineWidth: 0.8).allowsHitTesting(false))
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: uiState.isJournalOpen)
        .onChange(of: uiState.isJournalOpen) { _, open in
            if open { _ = noteStore.flushPendingSave() }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: uiState.isSwitcherOpen)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: uiState.isSettingsOpen)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: uiState.toastMessage)
    }

    private func closeSwitcher() {
        uiState.isSwitcherOpen = false
        uiState.focusEditorTrigger += 1
    }

    private func trashWithUndo(_ note: NoteItem) {
        let title = note.title
        guard noteStore.trashNote(id: note.id) else { return }
        uiState.showToast("已移入废纸篓：\(title)", undoLabel: "撤销") {
            if noteStore.restoreLastTrashedNote() {
                uiState.showToast("已恢复便签")
            }
        }
    }

    private func editor(compact: Bool) -> some View {
        MarkdownEditorView(
            noteIdentity: noteStore.activeNoteScopedIdentity,
            text: activeNote?.content ?? "",
            reloadRevision: noteStore.externalReloadRevision,
            fontSize: settings.fontSize,
            compact: compact,
            isNotePinned: isCurrentNotePinned,
            focusTrigger: uiState.focusEditorTrigger,
            isActive: !uiState.isJournalOpen && !uiState.isSettingsOpen && !uiState.isSwitcherOpen && uiState.schedulingSource == nil,
            linkedEntries: uiState.linkIdentity == noteStore.activeNoteScopedIdentity ? uiState.linkedEntries : [],
            revealSelection: uiState.revealSelection,
            revealRevision: uiState.revealRevision,
            onCapture: { uiState.captureSelection($0, location: $1) },
            onSchedule: { uiState.scheduleSelection($0, location: $1) },
            onReveal: { uiState.revealTask($0) },
            resolveAttachment: { noteStore.resolveAttachmentURL(for: $0) },
            onSaveAttachment: { data, ext in
                guard let link = noteStore.saveAttachment(data: data, fileExtension: ext) else { return nil }
                uiState.showToast("截图已存至 attachments/")
                return link
            },
            onOpenImagePreview: onOpenImagePreview,
            onTextChange: { noteStore.updateActiveNoteContent($0) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func warning(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message).lineLimit(3).help(message)
            Spacer(minLength: 0)
            Button("知道了") { noteStore.conflictMessage = nil }.buttonStyle(.plain)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(theme.danger)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(theme.danger.opacity(0.09))
    }

    private func footer(compact: Bool) -> some View {
        let inset = NoteChrome.horizontalInset(compact: compact)
        return HStack(spacing: 6) {
            if !noteStore.failedSaveNoteIds.isEmpty {
                Label("有便签未能保存", systemImage: "exclamationmark.triangle.fill")
                Spacer()
                Button("重试保存") {
                    let result = noteStore.flushPendingSave()
                    uiState.showToast(result.allSucceeded ? "已保存" : "保存仍失败，请检查磁盘或权限")
                }
                .buttonStyle(.plain)
                .fontWeight(.semibold)
            } else {
                if let note = activeNote, !note.isNewDraft {
                    Text(note.modifiedAt, format: .dateTime.month().day().hour().minute())
                        .monospacedDigit()
                        .lineLimit(1)
                        .help(note.filename)
                } else {
                    Text("新便签")
                }
                Spacer()
                if noteStore.hasUnsavedChanges {
                    Text("保存中…")
                } else if activeNote?.isNewDraft == true {
                    Text("输入后自动保存")
                } else {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                    Text("已保存")
                }
            }
        }
        .lineLimit(1)
        .font(.system(size: 11.5))
        .foregroundStyle(noteStore.failedSaveNoteIds.isEmpty ? theme.muted : theme.danger)
        .padding(.horizontal, inset)
        .padding(.top, 8)
        .padding(.bottom, compact ? 11 : 14)
    }

    private func headerBar(compact: Bool) -> some View {
        let inset = NoteChrome.horizontalInset(compact: compact)
        return HStack(spacing: compact ? 4 : 6) {
            Button {
                uiState.isSettingsOpen = false
                uiState.searchNotes()
            } label: {
                HStack(spacing: 6) {
                    if isCurrentNotePinned && hasActiveTitle {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.accent)
                    } else {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.muted)
                    }
                    Text(headerDisplayTitle)
                        .font(.system(size: 12.5, weight: hasActiveTitle ? .semibold : .medium))
                        .foregroundStyle(hasActiveTitle ? theme.ink : theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !compact {
                        Text("⌘K")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(theme.ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(8)))
            .help("切换或搜索便签 (⌘K)")

            Spacer(minLength: 6)

            Button { uiState.openJournal() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "calendar").font(.system(size: 13, weight: .medium))
                    if !compact { Text("今天").font(.system(size: 12.5, weight: .medium)) }
                }
                .padding(.horizontal, compact ? 7 : 9)
                .frame(height: 27)
                .foregroundStyle(theme.accent)
            }
            .buttonStyle(SubtleChromeButtonStyle(active: true, shape: .capsule))
            .help("子弹笔记 · 打开今天 (⌘T)")
            .accessibilityLabel("今日子弹笔记")

            Button {
                noteStore.createNewNote()
                uiState.focusEditorTrigger += 1
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(7)))
            .accessibilityLabel("新建便签")
            .help("新建空白便签 (⌘N)")

            Button(action: onTogglePinWindow) {
                Image(systemName: uiState.isWindowPinned ? "pin.fill" : "pin")
                    .font(.system(size: 13.5, weight: .medium))
                    .rotationEffect(.degrees(28))
                    .foregroundStyle(uiState.isWindowPinned ? theme.accent : theme.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(SubtleChromeButtonStyle(active: uiState.isWindowPinned, shape: .circle))
            .accessibilityLabel(uiState.isWindowPinned ? "取消固定窗口" : "固定窗口")
            .help(uiState.isWindowPinned ? "取消固定窗口，失焦时自动隐藏 (⇧⌘P)" : "固定窗口，失焦时保持显示 (⇧⌘P)")

            moreMenu
        }
        .lineLimit(1)
        .foregroundStyle(theme.secondary)
        .padding(.leading, inset - 6)
        .padding(.trailing, inset - 4)
        .frame(height: NoteChrome.headerHeight(compact: compact))
        .background(WindowDragArea())
        .overlay(alignment: .bottom) {
            theme.line.frame(height: 0.6)
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("今日子弹笔记 (⌘T)") { uiState.openJournal() }
            Button("回顾未完成任务 (⇧⌘M)") { uiState.openJournal(review: true) }
            Divider()
            if let note = activeNote {
                Button(isCurrentNotePinned ? "取消置顶此便签" : "置顶此便签") {
                    settings.togglePin(filename: note.filename)
                    uiState.showToast(settings.isPinned(filename: note.filename) ? "已置顶此便签" : "已取消置顶")
                }
                Button("复制全文 Markdown (⇧⌘C)") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.content, forType: .string)
                    uiState.showToast("已复制全文 Markdown")
                }
                Divider()
                Button("在 Obsidian 中打开") { noteStore.openInObsidian(note: note) }
                Button("在 Finder 中定位文件") { noteStore.revealInFinder(note: note) }
                Divider()
            }
            Button("偏好设置… (⌘,)") {
                uiState.isSwitcherOpen = false
                uiState.isSettingsOpen = true
            }
            if let note = activeNote, !note.isEmptyDraft {
                Divider()
                Button("移入废纸篓", role: .destructive) {
                    trashWithUndo(note)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .tint(theme.secondary)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .accessibilityLabel("更多操作")
        .help("更多操作")
    }
}
