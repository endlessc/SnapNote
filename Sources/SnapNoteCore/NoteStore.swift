import Foundation
import AppKit

public struct SaveFlushResult: Equatable {
    public let failedNoteIds: [String]
    public var allSucceeded: Bool { failedNoteIds.isEmpty }
}

public struct TrashedNoteSnapshot: Equatable {
    public let filename: String
    public let originalURL: URL
    public let trashedURL: URL?
    public let content: String
    public let wasPinned: Bool
}

private struct ScannedDiskFile: Sendable {
    let filename: String
    let url: URL
    let modifiedAt: Date
    let fingerprint: DiskFileFingerprint
    let content: String? // nil when skipped because fingerprint matched cached state
}

@MainActor
public final class NoteStore: ObservableObject {
    public let settings: AppSettings

    @Published public private(set) var notes: [NoteItem] = []
    @Published public var activeNoteId: String?
    @Published public var conflictMessage: String?
    @Published public var saveStatusText: String = "已同步"
    @Published public private(set) var failedSaveNoteIds: Set<String> = []
    @Published public private(set) var lastTrashedSnapshot: TrashedNoteSnapshot?
    /// Incremented whenever active note switches or is externally reloaded, so the text view refreshes cleanly.
    @Published public private(set) var externalReloadRevision: Int = 0
    /// Monotonically increases whenever `notes` or `pinnedFilenames` changes, useful for caching search results.
    @Published public private(set) var listDataVersion: Int = 0

    private var dirtyNoteIds: Set<String> = []
    private var lastWrittenContents: [String: String] = [:]
    private var saveTask: Task<Void, Never>?
    private var dirMonitorSource: DispatchSourceFileSystemObject?
    private var dirFileDescriptor: Int32 = -1
    private var debounceReloadTask: Task<Void, Never>?
    private var asyncReloadTask: Task<Void, Never>?
    private var directoryGeneration: Int = 0

    public init(settings: AppSettings) {
        self.settings = settings
        _ = ensureDirectoryExists()
        reloadFromDisk(initialLoad: true)
        startDirectoryWatcher()
    }

    deinit {
        dirMonitorSource?.cancel()
    }

    public var hasUnsavedChanges: Bool {
        !dirtyNoteIds.isEmpty || !failedSaveNoteIds.isEmpty
    }

    public var activeNote: NoteItem? {
        guard let activeNoteId else { return nil }
        return notes.first { $0.id == activeNoteId }
    }

    public var activeNoteScopedIdentity: String {
        activeNote?.scopedIdentity ?? settings.currentDirectoryKey
    }

    public var orderedNotes: [NoteItem] {
        let pinnedSet = Set(settings.pinnedFilenames)
        let byId = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        let pinned = settings.pinnedFilenames.compactMap { byId[$0] }
        let others = notes
            .filter { !pinnedSet.contains($0.id) }
            .sorted { $0.modifiedAt > $1.modifiedAt }
        return pinned + others
    }

    public func filteredNotes(query: String) -> (pinned: [NoteItem], recent: [NoteItem]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = trimmed
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        // Keep a writable editor when the last note is trashed, without listing its placeholder.
        let matched = orderedNotes.filter { note in
            !note.isEmptyDraft && terms.allSatisfy { note.searchableLowercased.contains($0) }
        }

        let pinnedSet = Set(settings.pinnedFilenames)
        return (
            pinned: matched.filter { pinnedSet.contains($0.id) },
            recent: matched.filter { !pinnedSet.contains($0.id) }
        )
    }

    // MARK: - Directory Setup & Safe Atomic Switching

    @discardableResult
    public func ensureDirectoryExists(at url: URL? = nil) -> URL {
        let dir = (url ?? settings.storageDirectoryURL).standardizedFileURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    public func switchStorageDirectory(to path: String) -> Bool {
        let targetURL = AppSettings.normalizedDirectoryURL(for: path)
        if targetURL == settings.storageDirectoryURL {
            return true
        }

        // 1. Ensure all pending edits in current directory are safely flushed first
        let flush = flushPendingSave()
        guard flush.allSucceeded, dirtyNoteIds.isEmpty, failedSaveNoteIds.isEmpty else {
            saveStatusText = "保存失败"
            conflictMessage = "当前目录存在未保存成功的便签，已中止切换目录以防丢失内容，请重试保存。"
            return false
        }

        // 2. Verify target directory is creatable and readable BEFORE mutating current state
        do {
            try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
            _ = try FileManager.default.contentsOfDirectory(
                at: targetURL,
                includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants]
            )
        } catch {
            conflictMessage = "无法访问目标目录「\(targetURL.lastPathComponent)」，已保持原目录。"
            return false
        }

        // 3. Cleanly commit directory switch and rebuild note list from scratch (zero URL/state bleed)
        discardEmptyDrafts(except: nil)
        stopDirectoryWatcher()
        asyncReloadTask?.cancel()
        asyncReloadTask = nil
        debounceReloadTask?.cancel()
        debounceReloadTask = nil

        directoryGeneration += 1
        settings.storageDirectoryPath = targetURL.path

        notes = []
        activeNoteId = nil
        dirtyNoteIds.removeAll()
        failedSaveNoteIds.removeAll()
        lastWrittenContents.removeAll()
        conflictMessage = nil

        reloadFromDisk(initialLoad: true)
        startDirectoryWatcher()
        return true
    }

    // MARK: - Synchronous & Incremental Async Disk Reload

    public func reloadFromDisk(initialLoad: Bool = false) {
        let dir = ensureDirectoryExists()
        let cachedFingerprints = buildCachedFingerprintMap(for: dir)
        guard let scanned = Self.scanDirectory(dir: dir, cachedFingerprints: cachedFingerprints) else {
            ensureAtLeastOneNote(initialLoad: initialLoad)
            return
        }
        applyScannedDirectory(scanned, dir: dir, initialLoad: initialLoad)
    }

    /// Non-blocking incremental refresh for floating panel show: panel renders instantly from cache,
    /// while file metadata + changed-file reads run off the main thread and merge safely under generation guard.
    public func refreshFromDiskInBackground() {
        let dir = settings.storageDirectoryURL
        let gen = directoryGeneration
        let cachedFingerprints = buildCachedFingerprintMap(for: dir)

        asyncReloadTask?.cancel()
        asyncReloadTask = Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) {
                Self.scanDirectory(dir: dir, cachedFingerprints: cachedFingerprints)
            }.value

            guard !Task.isCancelled, let self else { return }
            guard self.directoryGeneration == gen, self.settings.storageDirectoryURL == dir else { return }
            if let scanned {
                self.applyScannedDirectory(scanned, dir: dir, initialLoad: false)
            }
        }
    }

    private func buildCachedFingerprintMap(for dir: URL) -> [String: DiskFileFingerprint] {
        var map: [String: DiskFileFingerprint] = [:]
        for note in notes where !note.isNewDraft && note.url.deletingLastPathComponent().standardizedFileURL == dir {
            if let fp = note.diskFingerprint, lastWrittenContents[note.id] != nil {
                map[note.id] = fp
            }
        }
        return map
    }

    nonisolated private static func scanDirectory(
        dir: URL,
        cachedFingerprints: [String: DiskFileFingerprint]
    ) -> [ScannedDiskFile]? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return nil
        }

        // Trigger iCloud download for evicted .md.icloud placeholders
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") && name.hasSuffix(".md.icloud") {
                try? fm.startDownloadingUbiquitousItem(at: entry)
            }
        }

        var results: [ScannedDiskFile] = []
        results.reserveCapacity(entries.count)

        for entry in entries {
            let name = entry.lastPathComponent
            guard !name.hasPrefix("."), entry.pathExtension.lowercased() == "md" else { continue }

            let stdURL = entry.standardizedFileURL
            guard let fp = DiskFileFingerprint.from(url: stdURL) else { continue }
            let modDate = fp.modificationDate

            // Fast path: skip NSFileCoordinator + file read if (mtime, size, inode) is identical to cached state
            if let cached = cachedFingerprints[name], cached == fp {
                results.append(ScannedDiskFile(
                    filename: name,
                    url: stdURL,
                    modifiedAt: modDate,
                    fingerprint: fp,
                    content: nil
                ))
                continue
            }

            if let diskContent = coordinatedReadStringStatic(at: stdURL) {
                results.append(ScannedDiskFile(
                    filename: name,
                    url: stdURL,
                    modifiedAt: modDate,
                    fingerprint: fp,
                    content: diskContent
                ))
            }
        }
        return results
    }

    private func applyScannedDirectory(_ scanned: [ScannedDiskFile], dir: URL, initialLoad: Bool) {
        let existingByName = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        var loadedByName: [String: NoteItem] = [:]
        var newlyCreatedConflictCopies: [NoteItem] = []

        for file in scanned {
            let filename = file.filename
            let existing = existingByName[filename]
            let sameDirectoryExisting: NoteItem? = {
                guard let existing,
                      existing.url.deletingLastPathComponent().standardizedFileURL == dir else { return nil }
                return existing
            }()

            // Fast path: unchanged file on disk (content == nil)
            if file.content == nil, var kept = sameDirectoryExisting {
                kept.url = file.url
                kept.diskModificationDate = file.modifiedAt
                kept.diskFingerprint = file.fingerprint
                loadedByName[filename] = kept
                continue
            }

            guard let diskContent = file.content else { continue }

            if let existing = sameDirectoryExisting {
                let isDirty = dirtyNoteIds.contains(filename) || failedSaveNoteIds.contains(filename)
                let knownDisk = lastWrittenContents[filename] ?? (existing.isNewDraft ? nil : existing.content)
                let diskChangedExternally = (knownDisk == nil) || (diskContent != knownDisk)

                if diskChangedExternally {
                    if isDirty && existing.content != diskContent {
                        // True dual-end conflict: write conflict copy safely and CHECK result
                        if let conflictCopy = saveConflictCopy(baseFilename: filename, content: existing.content) {
                            conflictMessage = "检测到外部同时修改，你的本地版本已安全另存为「\(conflictCopy.filename)」"
                            newlyCreatedConflictCopies.append(conflictCopy)

                            var updated = existing
                            updated.url = file.url
                            updated.content = diskContent
                            updated.modifiedAt = file.modifiedAt
                            updated.diskModificationDate = file.modifiedAt
                            updated.diskFingerprint = file.fingerprint
                            updated.isNewDraft = false
                            loadedByName[filename] = updated
                            dirtyNoteIds.remove(filename)
                            failedSaveNoteIds.remove(filename)
                            lastWrittenContents[filename] = diskContent
                            if filename == activeNoteId {
                                externalReloadRevision += 1
                            }
                        } else {
                            // Conflict copy write FAILED: preserve local edit in memory & keep dirty, NEVER discard!
                            var preserved = existing
                            preserved.url = file.url
                            preserved.diskModificationDate = file.modifiedAt
                            preserved.diskFingerprint = file.fingerprint
                            loadedByName[filename] = preserved
                            dirtyNoteIds.insert(filename)
                            failedSaveNoteIds.insert(filename)
                            saveStatusText = "冲突未解决"
                            conflictMessage = "检测到外部同时修改，但冲突副本写入失败；已保留你的本地编辑，磁盘原件未被覆盖。"
                        }
                    } else if !isDirty {
                        // Clean external hot-reload
                        var updated = existing
                        updated.url = file.url
                        updated.content = diskContent
                        updated.modifiedAt = file.modifiedAt
                        updated.diskModificationDate = file.modifiedAt
                        updated.diskFingerprint = file.fingerprint
                        updated.isNewDraft = false
                        loadedByName[filename] = updated
                        lastWrittenContents[filename] = diskContent
                        if filename == activeNoteId {
                            externalReloadRevision += 1
                        }
                    } else {
                        // Local dirty content already equals disk content
                        var synced = existing
                        synced.url = file.url
                        synced.diskModificationDate = file.modifiedAt
                        synced.diskFingerprint = file.fingerprint
                        synced.isNewDraft = false
                        loadedByName[filename] = synced
                        dirtyNoteIds.remove(filename)
                        failedSaveNoteIds.remove(filename)
                        lastWrittenContents[filename] = diskContent
                    }
                } else {
                    var kept = existing
                    kept.url = file.url
                    kept.diskModificationDate = file.modifiedAt
                    kept.diskFingerprint = file.fingerprint
                    loadedByName[filename] = kept
                    if lastWrittenContents[filename] == nil {
                        lastWrittenContents[filename] = diskContent
                    }
                }
            } else {
                // Brand new file from disk (or freshly switched directory)
                let item = NoteItem(
                    filename: filename,
                    url: file.url,
                    content: diskContent,
                    modifiedAt: file.modifiedAt,
                    diskModificationDate: file.modifiedAt,
                    diskFingerprint: file.fingerprint,
                    isNewDraft: false
                )
                loadedByName[filename] = item
                lastWrittenContents[filename] = diskContent
            }
        }

        // Insert any conflict copies created during this reload
        for copy in newlyCreatedConflictCopies {
            loadedByName[copy.id] = copy
            lastWrittenContents[copy.id] = copy.content
        }

        // CRITICAL SAFETY INVARIANT:
        // Preserve ALL in-memory drafts AND ALL dirty/failed-save notes that are not yet on disk or failed to read.
        for existing in notes {
            guard existing.url.deletingLastPathComponent().standardizedFileURL == dir else { continue }
            if loadedByName[existing.id] == nil {
                let mustPreserve = existing.isNewDraft
                    || dirtyNoteIds.contains(existing.id)
                    || failedSaveNoteIds.contains(existing.id)
                if mustPreserve {
                    loadedByName[existing.id] = existing
                }
            }
        }

        let nextNotes = Array(loadedByName.values).sorted { $0.modifiedAt > $1.modifiedAt }
        if nextNotes != notes {
            notes = nextNotes
            listDataVersion += 1
        }

        // Prune pins only for files truly missing from the CURRENT directory
        let allNames = Set(notes.map(\.id))
        let prunedPins = settings.pinnedFilenames.filter { allNames.contains($0) }
        if prunedPins != settings.pinnedFilenames {
            settings.pinnedFilenames = prunedPins
        }

        ensureAtLeastOneNote(initialLoad: initialLoad)
    }

    private func ensureAtLeastOneNote(initialLoad: Bool) {
        if notes.isEmpty {
            _ = createNewNote(selectImmediately: true)
            return
        }

        if initialLoad || activeNoteId == nil || !notes.contains(where: { $0.id == activeNoteId }) {
            if let last = settings.lastOpenedFilename, notes.contains(where: { $0.id == last }) {
                activeNoteId = last
            } else {
                activeNoteId = orderedNotes.first?.id
            }
            if let activeNoteId {
                settings.lastOpenedFilename = activeNoteId
            }
            externalReloadRevision += 1
        }
    }

    // MARK: - Create / Select / Edit / Save

    @discardableResult
    public func createNewNote(selectImmediately: Bool = true) -> NoteItem {
        _ = flushPendingSave()
        discardEmptyDrafts(except: nil)

        var existing = Set(notes.map(\.id))
        // A new draft created in the same second must not claim the file reserved for Undo.
        if let trashed = lastTrashedSnapshot,
           trashed.originalURL.deletingLastPathComponent().standardizedFileURL == settings.storageDirectoryURL {
            existing.insert(trashed.filename)
        }
        let filename = MarkdownLineParser.timestampFilename(existingNames: existing)
        let url = ensureDirectoryExists().appendingPathComponent(filename).standardizedFileURL
        let draft = NoteItem(
            filename: filename,
            url: url,
            content: "",
            modifiedAt: Date(),
            diskModificationDate: nil,
            diskFingerprint: nil,
            isNewDraft: true
        )
        notes.insert(draft, at: 0)
        listDataVersion += 1
        if selectImmediately {
            activeNoteId = draft.id
            settings.lastOpenedFilename = draft.id
            conflictMessage = nil
            externalReloadRevision += 1
        }
        return draft
    }

    public func selectNote(id: String) {
        guard id != activeNoteId else { return }
        _ = flushPendingSave()
        discardEmptyDrafts(except: id)
        guard notes.contains(where: { $0.id == id }) else { return }
        activeNoteId = id
        settings.lastOpenedFilename = id
        conflictMessage = nil
        externalReloadRevision += 1
    }

    public func updateActiveNoteContent(_ newContent: String) {
        guard let activeNoteId,
              let idx = notes.firstIndex(where: { $0.id == activeNoteId }) else { return }

        guard notes[idx].content != newContent else { return }

        notes[idx].content = newContent
        notes[idx].modifiedAt = Date()
        listDataVersion += 1

        if !notes[idx].isEffectivelyEmpty {
            // Keep `isNewDraft` as true until the FIRST disk write succeeds!
            dirtyNoteIds.insert(activeNoteId)
            saveStatusText = "保存中…"
            scheduleDebouncedSave(for: activeNoteId)
        } else if !notes[idx].isNewDraft || FileManager.default.fileExists(atPath: notes[idx].url.path) {
            dirtyNoteIds.insert(activeNoteId)
            scheduleDebouncedSave(for: activeNoteId)
        } else {
            // User erased all text from an unpersisted draft -> clean, no disk write needed
            dirtyNoteIds.remove(activeNoteId)
            failedSaveNoteIds.remove(activeNoteId)
            saveStatusText = "已同步"
        }
    }

    private func scheduleDebouncedSave(for noteId: String) {
        saveTask?.cancel()
        let gen = directoryGeneration
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self, self.directoryGeneration == gen else { return }
            self.saveNoteImmediately(id: noteId)
        }
    }

    @discardableResult
    public func flushPendingSave() -> SaveFlushResult {
        saveTask?.cancel()
        saveTask = nil
        let pending = Array(dirtyNoteIds.union(failedSaveNoteIds))
        var failed: [String] = []
        for id in pending {
            if !saveNoteImmediately(id: id) {
                // Only treat as failure if note still exists and wasn't an intentionally skipped empty draft
                if let note = notes.first(where: { $0.id == id }), !note.isEmptyDraft {
                    failed.append(id)
                }
            }
        }
        return SaveFlushResult(failedNoteIds: failed)
    }

    @discardableResult
    public func saveNoteImmediately(id: String) -> Bool {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else {
            dirtyNoteIds.remove(id)
            failedSaveNoteIds.remove(id)
            return false
        }
        let note = notes[idx]

        // Never create a disk file for an empty unsaved draft
        if note.isEmptyDraft {
            dirtyNoteIds.remove(id)
            failedSaveNoteIds.remove(id)
            return false
        }

        let dir = ensureDirectoryExists()
        let targetURL = note.url.standardizedFileURL

        // Check for silent external conflict before overwriting an existing file
        if FileManager.default.fileExists(atPath: targetURL.path),
           let knownDisk = lastWrittenContents[id],
           let diskContent = Self.coordinatedReadStringStatic(at: targetURL),
           diskContent != knownDisk,
           diskContent != note.content {
            if let conflictCopy = saveConflictCopy(baseFilename: note.filename, content: diskContent) {
                conflictMessage = "检测到外部修改，已将外部版本保留为「\(conflictCopy.filename)」"
                if !notes.contains(where: { $0.id == conflictCopy.id }) {
                    notes.append(conflictCopy)
                    lastWrittenContents[conflictCopy.id] = conflictCopy.content
                    listDataVersion += 1
                }
            } else {
                // Conflict copy failed -> ABORT overwriting disk file so BOTH versions stay safe!
                dirtyNoteIds.insert(id)
                failedSaveNoteIds.insert(id)
                saveStatusText = "保存失败"
                conflictMessage = "检测到外部修改，但冲突副本写入失败；已中止覆盖以保护双方内容。"
                return false
            }
        }

        guard Self.coordinatedWriteStringStatic(note.content, to: targetURL) else {
            dirtyNoteIds.insert(id)
            failedSaveNoteIds.insert(id)
            saveStatusText = "保存失败"
            return false
        }

        let fp = DiskFileFingerprint.from(url: targetURL)
        let newMod = fp?.modificationDate ?? Date()

        // Re-locate index in case conflict copy appended to `notes`
        if let freshIdx = notes.firstIndex(where: { $0.id == id }) {
            notes[freshIdx].url = targetURL
            notes[freshIdx].diskModificationDate = newMod
            notes[freshIdx].diskFingerprint = fp
            notes[freshIdx].isNewDraft = false
        }
        _ = dir
        lastWrittenContents[id] = note.content
        dirtyNoteIds.remove(id)
        failedSaveNoteIds.remove(id)
        saveStatusText = "已自动保存"
        return true
    }

    /// Automatically removes unsaved empty drafts so storage directory stays clean.
    public func discardEmptyDrafts(except keepId: String?) {
        let toRemove = notes.filter { $0.id != keepId && $0.isEmptyDraft }
        guard !toRemove.isEmpty else { return }

        let removeIds = Set(toRemove.map(\.id))
        for note in toRemove {
            // Unsaved drafts own no file. A file at this path could have arrived via sync.
            dirtyNoteIds.remove(note.id)
            failedSaveNoteIds.remove(note.id)
            lastWrittenContents.removeValue(forKey: note.id)
            settings.removePin(filename: note.id)
        }
        notes.removeAll { removeIds.contains($0.id) }
        listDataVersion += 1
    }

    public func handlePanelWillHide() {
        _ = flushPendingSave()
        let currentWasEmptyDraft = activeNote?.isEmptyDraft == true
        discardEmptyDrafts(except: nil)
        if currentWasEmptyDraft {
            if let fallback = orderedNotes.first?.id {
                activeNoteId = fallback
                settings.lastOpenedFilename = fallback
                externalReloadRevision += 1
            } else {
                _ = createNewNote(selectImmediately: true)
            }
        }
    }

    public func handlePanelDidShow() {
        // Fast incremental metadata reload: skips reading unchanged files (drops 1000-note reload from >1s to a few ms)
        reloadFromDisk(initialLoad: false)
    }

    // MARK: - Trash (Recoverable, Attachments Kept Safe)

    @discardableResult
    public func trashNote(id: String) -> Bool {
        _ = flushPendingSave()
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return false }
        let note = notes[idx]
        guard !note.isEmptyDraft else { return false }
        let wasPinned = settings.isPinned(filename: id)
        var trashedItemURL: NSURL?

        if FileManager.default.fileExists(atPath: note.url.path) {
            do {
                try FileManager.default.trashItem(at: note.url, resultingItemURL: &trashedItemURL)
            } catch {
                return false
            }
        }

        if !note.isEffectivelyEmpty || trashedItemURL != nil {
            lastTrashedSnapshot = TrashedNoteSnapshot(
                filename: note.filename,
                originalURL: note.url,
                trashedURL: trashedItemURL as URL?,
                content: note.content,
                wasPinned: wasPinned
            )
        }

        notes.remove(at: idx)
        dirtyNoteIds.remove(id)
        failedSaveNoteIds.remove(id)
        lastWrittenContents.removeValue(forKey: id)
        settings.removePin(filename: id)
        listDataVersion += 1

        if activeNoteId == id {
            if let next = orderedNotes.first {
                activeNoteId = next.id
                settings.lastOpenedFilename = next.id
            } else {
                activeNoteId = nil
                _ = createNewNote(selectImmediately: true)
            }
            externalReloadRevision += 1
        }
        return true
    }

    @discardableResult
    public func restoreLastTrashedNote() -> Bool {
        guard let snapshot = lastTrashedSnapshot else { return false }
        let targetDir = snapshot.originalURL.deletingLastPathComponent().standardizedFileURL
        guard targetDir == settings.storageDirectoryURL else { return false }

        let targetURL = snapshot.originalURL.standardizedFileURL
        let fm = FileManager.default
        var restored = false

        if let trashedURL = snapshot.trashedURL,
           fm.fileExists(atPath: trashedURL.path),
           !fm.fileExists(atPath: targetURL.path) {
            do {
                try fm.moveItem(at: trashedURL, to: targetURL)
                restored = true
            } catch {
                restored = false
            }
        }

        if !restored {
            guard Self.coordinatedWriteStringStatic(snapshot.content, to: targetURL) else {
                return false
            }
        }

        let fp = DiskFileFingerprint.from(url: targetURL)
        let mod = fp?.modificationDate ?? Date()
        let item = NoteItem(
            filename: snapshot.filename,
            url: targetURL,
            content: snapshot.content,
            modifiedAt: mod,
            diskModificationDate: mod,
            diskFingerprint: fp,
            isNewDraft: false
        )

        notes.removeAll { $0.id == item.id }
        notes.insert(item, at: 0)
        lastWrittenContents[item.id] = item.content
        if snapshot.wasPinned && !settings.isPinned(filename: item.filename) {
            settings.togglePin(filename: item.filename)
        }
        discardEmptyDrafts(except: item.id)
        activeNoteId = item.id
        settings.lastOpenedFilename = item.id
        lastTrashedSnapshot = nil
        listDataVersion += 1
        externalReloadRevision += 1
        return true
    }

    // MARK: - Attachments (PixPin / Clipboard Paste / Drag-Drop & Obsidian WikiLink Read)

    public var attachmentsDirectoryURL: URL {
        ensureDirectoryExists().appendingPathComponent("attachments", isDirectory: true)
    }

    public func saveAttachment(data: Data, fileExtension: String = "png") -> String? {
        let attDir = attachmentsDirectoryURL
        do {
            try FileManager.default.createDirectory(at: attDir, withIntermediateDirectories: true)
            let filename = MarkdownLineParser.attachmentFilename(ext: fileExtension)
            let targetURL = attDir.appendingPathComponent(filename)
            try data.write(to: targetURL, options: .atomic)
            return "![](attachments/\(filename))"
        } catch {
            return nil
        }
    }

    public func resolveAttachmentURL(for rawTarget: String) -> URL? {
        let fm = FileManager.default
        let baseDir = settings.storageDirectoryURL

        let direct = baseDir.appendingPathComponent(rawTarget)
        if fm.fileExists(atPath: direct.path) {
            return direct
        }

        let justName = URL(fileURLWithPath: rawTarget).lastPathComponent
        let inAttachments = baseDir.appendingPathComponent("attachments", isDirectory: true).appendingPathComponent(justName)
        if fm.fileExists(atPath: inAttachments.path) {
            return inAttachments
        }

        if let vaultRoot = findObsidianVaultRoot(from: baseDir) {
            let atVaultRoot = vaultRoot.appendingPathComponent(rawTarget)
            if fm.fileExists(atPath: atVaultRoot.path) {
                return atVaultRoot
            }
            let byNameAtVaultRoot = vaultRoot.appendingPathComponent(justName)
            if fm.fileExists(atPath: byNameAtVaultRoot.path) {
                return byNameAtVaultRoot
            }
            let vaultAttachments = vaultRoot.appendingPathComponent("attachments", isDirectory: true).appendingPathComponent(justName)
            if fm.fileExists(atPath: vaultAttachments.path) {
                return vaultAttachments
            }
        }

        return nil
    }

    // MARK: - Obsidian & Finder Integration

    public func findObsidianVaultRoot(from startDir: URL) -> URL? {
        let fm = FileManager.default
        var current = startDir.standardizedFileURL
        for _ in 0..<8 {
            let obsidianDir = current.appendingPathComponent(".obsidian", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: obsidianDir.path, isDirectory: &isDir), isDir.boolValue {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    public func obsidianURL(for note: NoteItem) -> URL? {
        let dir = settings.storageDirectoryURL
        guard let vaultRoot = findObsidianVaultRoot(from: dir) else { return nil }
        let vaultName = vaultRoot.lastPathComponent
        let notePath = note.url.standardizedFileURL.path
        let rootPath = vaultRoot.standardizedFileURL.path
        guard notePath.hasPrefix(rootPath + "/") else { return nil }
        let relPath = String(notePath.dropFirst(rootPath.count + 1))

        var comps = URLComponents()
        comps.scheme = "obsidian"
        comps.host = "open"
        comps.queryItems = [
            URLQueryItem(name: "vault", value: vaultName),
            URLQueryItem(name: "file", value: relPath)
        ]
        return comps.url
    }

    public func openInObsidian(note: NoteItem) {
        _ = flushPendingSave()
        if let obsURL = obsidianURL(for: note) {
            NSWorkspace.shared.open(obsURL)
        } else if FileManager.default.fileExists(atPath: note.url.path) {
            NSWorkspace.shared.open(note.url)
        }
    }

    public func openStorageInObsidian() {
        let dir = ensureDirectoryExists()
        if let vaultRoot = findObsidianVaultRoot(from: dir) {
            var comps = URLComponents()
            comps.scheme = "obsidian"
            comps.host = "open"
            comps.queryItems = [URLQueryItem(name: "vault", value: vaultRoot.lastPathComponent)]
            if let url = comps.url {
                NSWorkspace.shared.open(url)
                return
            }
        }
        NSWorkspace.shared.open(dir)
    }

    public func revealInFinder(note: NoteItem) {
        _ = flushPendingSave()
        if FileManager.default.fileExists(atPath: note.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([note.url])
        } else {
            NSWorkspace.shared.open(ensureDirectoryExists())
        }
    }

    public func revealDirectoryInFinder() {
        NSWorkspace.shared.open(ensureDirectoryExists())
    }

    // MARK: - Conflict Copy Helper (Byte-Safe + Verified Write)

    private func saveConflictCopy(baseFilename: String, content: String) -> NoteItem? {
        let dir = ensureDirectoryExists()
        var counter = 1
        var candidate = MarkdownLineParser.conflictCopyFilename(baseFilename: baseFilename, counter: counter)
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path) && counter < 999 {
            counter += 1
            candidate = MarkdownLineParser.conflictCopyFilename(baseFilename: baseFilename, counter: counter)
        }
        let targetURL = dir.appendingPathComponent(candidate).standardizedFileURL
        guard Self.coordinatedWriteStringStatic(content, to: targetURL) else {
            return nil
        }
        let fp = DiskFileFingerprint.from(url: targetURL)
        return NoteItem(
            filename: candidate,
            url: targetURL,
            content: content,
            modifiedAt: fp?.modificationDate ?? Date(),
            diskModificationDate: fp?.modificationDate,
            diskFingerprint: fp,
            isNewDraft: false
        )
    }

    // MARK: - File Coordination (iCloud Safe)

    nonisolated private static func coordinatedReadStringStatic(at url: URL) -> String? {
        var result: String?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
            result = try? String(contentsOf: readURL, encoding: .utf8)
        }
        if result == nil {
            result = try? String(contentsOf: url, encoding: .utf8)
        }
        return result
    }

    nonisolated private static func coordinatedWriteStringStatic(_ content: String, to url: URL) -> Bool {
        guard let data = content.data(using: .utf8) else { return false }
        var succeeded = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { writeURL in
            do {
                try data.write(to: writeURL, options: .atomic)
                succeeded = true
            } catch {
                succeeded = false
            }
        }
        if !succeeded {
            do {
                try data.write(to: url, options: .atomic)
                succeeded = true
            } catch {
                succeeded = false
            }
        }
        return succeeded
    }

    // MARK: - Directory Watcher

    private func startDirectoryWatcher() {
        stopDirectoryWatcher()
        let dir = ensureDirectoryExists()
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        dirFileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleExternalReload()
            }
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        dirMonitorSource = source
        source.resume()
    }

    private func stopDirectoryWatcher() {
        dirMonitorSource?.cancel()
        dirMonitorSource = nil
        dirFileDescriptor = -1
    }

    private func scheduleExternalReload() {
        debounceReloadTask?.cancel()
        let gen = directoryGeneration
        debounceReloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, self.directoryGeneration == gen else { return }
            self.refreshFromDiskInBackground()
        }
    }
}
