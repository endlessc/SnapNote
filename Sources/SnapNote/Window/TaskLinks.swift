import AppKit
import Combine
import SnapNoteCore

extension PanelUIState {
    func bind(to controller: FloatingPanelController) {
        owner = controller
        controller.settings.$smartInput.removeDuplicates()
            .sink { [weak self] enabled in self?.journal.smartInput = enabled }
            .store(in: &subscriptions)
        // Never scan on each keystroke. The editor re-resolves its cached UTF-16 ranges locally.
        controller.noteStore.$activeNoteId.removeDuplicates()
            .combineLatest(controller.settings.$storageDirectoryPath.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshLinks() }
            .store(in: &subscriptions)
        journal.$isWriting.removeDuplicates().dropFirst().filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshLinks() }
            .store(in: &subscriptions)
    }

    func refreshLinks() {
        linkLookup?.cancel()
        guard let owner else { return }
        let identity = owner.noteStore.activeNoteScopedIdentity
        if linkIdentity != identity {
            if let pending = schedulingIdentity, pending != identity { cancelSelectionDate() }
            linkIdentity = identity
            linkedEntries = []
        }
        guard !isJournalOpen, let note = owner.noteStore.activeNote, !note.isNewDraft else { return }
        let directory = owner.settings.storageDirectoryURL
        let filename = note.filename
        linkLookup = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
                let links = try await JournalFiles(root: directory).availableLinks(filename: filename)
                guard !Task.isCancelled, let self, !self.isJournalOpen,
                      self.owner?.noteStore.activeNoteScopedIdentity == identity,
                      self.settings?.storageDirectoryURL == directory else { return }
                if self.linkedEntries != links { self.linkedEntries = links }
            } catch {
                // The next explicit capture performs a coordinated read and reports any error.
                if !Task.isCancelled { self?.linkedEntries = [] }
            }
        }
    }

    func scheduleSelection(_ quote: String, location: Int) {
        guard let note = owner?.noteStore.activeNote, !isJournalOpen, !isSwitcherOpen,
              !isSettingsOpen, !journal.isWriting else { return }
        let selection = JournalSource(filename: note.filename, quote: quote, location: location, title: note.title)
        guard selection.range(in: note.content)?.location == location else {
            showToast("选区已变化，请重新选择文字")
            return
        }
        dismissToast()
        schedulingIdentity = note.scopedIdentity
        schedulingSource = selection
    }

    func cancelSelectionDate() {
        guard schedulingSource != nil else { return }
        schedulingSource = nil
        schedulingIdentity = nil
        focusEditorTrigger += 1
    }

    func confirmSelectionDate(_ day: String) {
        guard let selection = schedulingSource else { return }
        let identity = schedulingIdentity
        cancelSelectionDate()
        guard identity == owner?.noteStore.activeNoteScopedIdentity,
              JournalMarkdown.isValidDay(day), day >= JournalDay.today else {
            showToast("已切换便签或日期已过，请重新安排")
            return
        }
        captureSelection(selection.quote, location: selection.location, day: day)
    }

    func captureSelection(_ quote: String, location: Int) {
        captureSelection(quote, location: location, day: nil)
    }

    private func captureSelection(_ quote: String, location: Int, day: String?) {
        guard let owner, let note = owner.noteStore.activeNote,
              !isJournalOpen, !isSettingsOpen, !isSwitcherOpen else { return }
        let dir = owner.settings.storageDirectoryURL
        let source = JournalSource(filename: note.filename, quote: quote, location: location, title: note.title)
        guard note.url.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
              let range = source.range(in: note.content), range.location == location else {
            showToast("选区已变化，请重新选择文字")
            return
        }
        if linkIdentity == note.scopedIdentity, let existing = linkedEntries.first(where: {
            $0.source?.filename == note.filename && $0.source?.range(in: note.content) == range && $0.kind != .cancelled
        }) {
            revealTask(existing)
            return
        }
        guard !journal.isWriting else { showToast("正在保存任务，请稍后再试"); return }
        guard !owner.noteStore.flushPendingSave().failedNoteIds.contains(note.id) else {
            showToast("原便签尚未保存，暂未创建任务")
            return
        }
        journal.capture(source, in: dir, on: day, sourceText: note.content) { [weak self] result in
            guard let self, self.settings?.storageDirectoryURL == dir else { return }
            switch result {
            case .failure(let error): self.showToast(error.localizedDescription)
            case .success(let task):
                guard self.owner?.noteStore.activeNoteScopedIdentity == note.scopedIdentity else { return }
                if !self.linkedEntries.contains(task) { self.linkedEntries.insert(task, at: 0) }
                guard !self.isJournalOpen else { return }
                let status = task.kind == .done ? "这条任务已完成" :
                    task.day == JournalDay.today ? "已加入今天" : "任务已在 \(JournalDay.short(task.day))"
                self.showToast(status, undoLabel: "查看任务") { [weak self] in
                    guard self?.settings?.storageDirectoryURL == dir else { return }
                    self?.revealTask(task)
                }
            }
        }
    }

    func revealTask(_ entry: JournalEntry) {
        guard let settings else { return }
        dismissToast()
        isSettingsOpen = false
        isSwitcherOpen = false
        if !isJournalOpen { enterJournal() }
        journal.showEntry(entry, in: settings.storageDirectoryURL)
    }

    func revealSource(_ entry: JournalEntry) {
        guard let owner, let source = entry.source else { return }
        let store = owner.noteStore
        guard let note = store.notes.first(where: { $0.filename == source.filename }),
              note.url.deletingLastPathComponent().standardizedFileURL.path == owner.settings.currentDirectoryKey else {
            showToast("未找到原便签，可能已移动或更名")
            return
        }
        store.selectNote(id: note.id)
        guard store.activeNoteId == note.id else { return }
        dismissToast()
        isSwitcherOpen = false
        isSettingsOpen = false
        revealSelection = source.range(in: note.content)
        revealRevision += 1
        closeJournal()
        if !owner.panel.isVisible {
            owner.show()
        } else {
            owner.focusPanel()
        }
        if revealSelection == nil {
            showToast("已打开原便签，原句有改动或存在多处匹配")
        }
    }

    func focusTask(_ entry: JournalEntry, at point: NSPoint? = nil) {
        guard isJournalOpen, !isSettingsOpen, !isSwitcherOpen, let owner else { return }
        guard journal.beginFocus(entry) else { return }
        dismissToast()
        owner.presentFocus(at: point, hideParent: point != nil)
    }

    func toggleFocusTask(_ entry: JournalEntry) {
        guard let owner else { return }
        if journal.isFocused(entry) {
            owner.removeFocusedTask(id: entry.id)
        } else {
            focusTask(entry, at: nil)
        }
    }
}
