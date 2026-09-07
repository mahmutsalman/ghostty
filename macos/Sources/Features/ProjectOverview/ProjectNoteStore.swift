import Foundation
import OSLog

/// Custom fork (Slice 6): loads and saves the Project Overview's notes.
///
/// Design notes:
///
///   * **No polling.** `StreamColorBridge` polls because an external daemon pushes events that must
///     land while you're typing. Notes are only ever *visible* while the overview is open, so we
///     re-read on open if the file changed on disk. That gives two Ghostty instances (release +
///     debug) a fresh view for free, with zero background cost.
///   * **Debounced, merged, atomic writes.** Every keystroke marks a key dirty; the actual write is
///     coalesced. On write we re-read the file and merge *per key* by `updatedAt` rather than
///     stomping the whole document, so a second instance editing a different project is not
///     clobbered.
///   * **`flushNow()` matters.** A 600ms debounce plus ⌘Q is a data-loss window. Callers flush on
///     overview hide, on jump, and from `applicationWillTerminate`.
final class ProjectNoteStore {
    static let shared = ProjectNoteStore()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ProjectNoteStore.self))

    /// Same directory as `StreamColorBridge.bridgeURL`.
    static let url: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/projects.json")

    private static let debounceInterval: TimeInterval = 0.6

    private var document = ProjectNoteDocument()

    /// Keys edited since the last successful write.
    private var dirtyKeys = Set<String>()

    private var flushWork: DispatchWorkItem?

    /// The file's modification date as of our last read, so `reloadIfChangedOnDisk()` can skip the
    /// decode when nothing has changed.
    private var lastReadModificationDate: Date?

    private init() {
        reloadIfChangedOnDisk(force: true)
    }

    // MARK: - Reading

    func note(for key: String) -> ProjectNote {
        document.notes[key] ?? ProjectNote(text: "")
    }

    /// Modification date of `projects.json`, or `nil` if it doesn't exist yet.
    private static func modificationDate() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.modificationDate] as? Date
    }

    /// Re-read the file if it changed since we last looked. Called when the overview opens.
    func reloadIfChangedOnDisk(force: Bool = false) {
        let modified = Self.modificationDate()
        if !force, let modified, modified == lastReadModificationDate { return }

        guard let loaded = Self.read() else { return }

        // Don't drop edits the user has made but that haven't been flushed yet.
        var merged = loaded
        for key in dirtyKeys {
            if let mine = document.notes[key] { merged.notes[key] = mine }
        }
        document = merged
        lastReadModificationDate = modified
    }

    private static func read() -> ProjectNoteDocument? {
        guard let data = try? Data(contentsOf: url) else {
            // No file yet is the normal first-run case, not an error.
            return ProjectNoteDocument()
        }
        do {
            var document = try JSONDecoder.projectNotes.decode(ProjectNoteDocument.self, from: data)

            // v1 keyed notes by working-directory path; v2 keys them by tab. The old keys can't be
            // mapped onto tabs, so drop them rather than showing a note against the wrong project.
            // Nothing is deleted from disk here -- the file is only rewritten when an edit is made.
            //
            // v1 entries were text-only, which is why dropping them was acceptable. v2/v3 entries
            // hold images, so they are KEPT: they simply stop matching any live tab and show up as
            // unattached sessions in the overview, where they can be re-bound by hand.
            if document.schemaVersion < 2 {
                logger.info("dropping \(document.notes.count) path-keyed note(s) from schema v1")
                document.notes = [:]
            }
            if document.schemaVersion < ProjectNoteDocument.currentVersion {
                document.schemaVersion = ProjectNoteDocument.currentVersion
            }

            return document
        } catch {
            logger.warning("failed to decode projects.json, ignoring: \(error, privacy: .public)")
            return nil
        }
    }

    // MARK: - Writing

    func setNoteText(_ text: String, for key: String) {
        var note = document.notes[key] ?? ProjectNote()
        guard note.text != text else { return }
        note.text = text
        note.updatedAt = Date()
        document.notes[key] = note
        dirtyKeys.insert(key)
        scheduleFlush()
    }

    /// Every stored session that no live tab is currently using.
    ///
    /// This is what the overview's "unattached sessions" row lists: notes and images whose tab was
    /// closed, plus everything written before keys carried a project. Sorted newest first, because
    /// the one you want back is almost always the one you just lost.
    func unattachedKeys(excluding live: Set<String>) -> [String] {
        document.notes
            .filter { !live.contains($0.key) && $0.value.hasRescuableContent }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
            .map(\.key)
    }

    /// Move a stored session onto a new key, so a closed session can be adopted by a live tab.
    ///
    /// Images are **not** moved on disk: `ProjectAttachment.relativePath` is absolute within the
    /// attachments directory, so the files stay exactly where they are and only the JSON entry
    /// moves. Nothing is ever copied or deleted.
    ///
    /// If the destination already holds a session, the two are merged rather than one overwriting
    /// the other -- losing a note to a mis-click is not an acceptable failure here.
    func rebind(from oldKey: String, to newKey: String) {
        guard oldKey != newKey, let source = document.notes[oldKey] else { return }

        var target = document.notes[newKey] ?? ProjectNote()
        let existing = Set(target.attachments.map(\.id))
        target.attachments.append(contentsOf: source.attachments.filter { !existing.contains($0.id) })

        if target.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            target.text = source.text
        } else if !source.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  target.text != source.text {
            target.text += "\n\n" + source.text
        }

        if target.activeAttachmentID == nil { target.activeAttachmentID = source.activeAttachmentID }
        if target.projectPath == nil { target.projectPath = source.projectPath }
        if target.lastTitle == nil { target.lastTitle = source.lastTitle }
        target.updatedAt = Date()

        document.notes[newKey] = target
        document.notes.removeValue(forKey: oldKey)
        dirtyKeys.insert(newKey)
        dirtyKeys.insert(oldKey)
        flushNow()
    }

    /// How many past conversations a tab remembers. Enough to cover "I restarted claude twice
    /// today"; not so many that the menu becomes the picker this feature exists to avoid.
    static let claudeSessionHistoryLimit = 5

    /// Record the Claude Code conversation running in a session's tab.
    ///
    /// Unlike `recordContext` this **does** create an entry for a key it has not seen: a tab with
    /// no note and no images still needs its conversation remembered, and that is the common case
    /// (`claude` is started in a fresh tab from `~`).
    ///
    /// Re-recording the same id refreshes its label rather than adding a duplicate, because the
    /// tab title only becomes descriptive a few seconds after `claude` starts.
    func recordClaudeSession(id: String, label: String?, cwd: String?, for key: String) {
        var note = document.notes[key] ?? ProjectNote()

        if let existing = note.claudeSessions.first, existing.id == id, existing.label == label {
            return   // nothing changed; do not churn the file on every focus change
        }

        var sessions = note.claudeSessions.filter { $0.id != id }
        sessions.insert(
            ClaudeSessionRef(id: id, label: label, cwd: cwd, recordedAt: Date()),
            at: 0)
        if sessions.count > Self.claudeSessionHistoryLimit {
            sessions = Array(sessions.prefix(Self.claudeSessionHistoryLimit))
        }

        note.claudeSessions = sessions
        note.updatedAt = Date()
        document.notes[key] = note
        dirtyKeys.insert(key)
        scheduleFlush()
    }

    /// Remember where a session lives, so an unattached entry can describe itself later.
    func recordContext(projectPath: String?, title: String?, for key: String) {
        guard document.notes[key] != nil else { return }   // don't create an entry just for context
        var note = document.notes[key]!
        var changed = false
        if let projectPath, note.projectPath != projectPath { note.projectPath = projectPath; changed = true }
        if let title, !title.isEmpty, note.lastTitle != title { note.lastTitle = title; changed = true }
        guard changed else { return }
        note.updatedAt = Date()
        document.notes[key] = note
        dirtyKeys.insert(key)
        scheduleFlush()
    }

    // MARK: - Attachments

    /// Attach an image to a session and (by default) make it the one on screen.
    ///
    /// Flushed immediately rather than debounced: pasting a screenshot is rare and the write is
    /// tiny, so there is no reason to leave a 600ms window between "I pasted it" and "it is safe".
    func addAttachment(_ attachment: ProjectAttachment, for key: String, makeActive: Bool = true) {
        var note = document.notes[key] ?? ProjectNote()
        note.attachments.append(attachment)
        if makeActive { note.activeAttachmentID = attachment.id }
        note.updatedAt = Date()
        document.notes[key] = note
        dirtyKeys.insert(key)
        flushNow()
    }

    /// Choose which attachment a session shows. `nil` shows nothing.
    func setActiveAttachment(_ id: UUID?, for key: String) {
        var note = document.notes[key] ?? ProjectNote()
        guard note.activeAttachmentID != id else { return }
        note.activeAttachmentID = id
        note.updatedAt = Date()
        document.notes[key] = note
        dirtyKeys.insert(key)
        flushNow()
    }

    /// Detach an image from a session.
    ///
    /// 🔴 This removes the JSON entry only. **The sidecar file is deliberately left on disk** — see
    /// ADR-0004. The user prunes images in Finder, where the Trash makes it undoable.
    func removeAttachment(id: UUID, for key: String) {
        guard var note = document.notes[key] else { return }
        guard let index = note.attachments.firstIndex(where: { $0.id == id }) else { return }
        note.attachments.remove(at: index)
        if note.activeAttachmentID == id {
            note.activeAttachmentID = note.attachments.first?.id
        }
        note.updatedAt = Date()
        document.notes[key] = note
        dirtyKeys.insert(key)
        flushNow()
    }

    private func scheduleFlush() {
        flushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        flushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceInterval, execute: work)
    }

    /// Write any pending edits synchronously. Safe to call when nothing is dirty.
    func flushNow() {
        flushWork?.cancel()
        flushWork = nil
        flush()
    }

    private func flush() {
        guard !dirtyKeys.isEmpty else { return }

        var onDisk = Self.read() ?? ProjectNoteDocument()

        // A newer build wrote this file and may use fields we'd silently drop on re-encode. Leave it
        // alone rather than downgrading the user's data.
        guard onDisk.schemaVersion <= ProjectNoteDocument.currentVersion else {
            Self.logger.warning(
                "projects.json has schemaVersion \(onDisk.schemaVersion) > \(ProjectNoteDocument.currentVersion); refusing to write")
            return
        }
        onDisk.schemaVersion = ProjectNoteDocument.currentVersion

        // Merge per key rather than replacing the document: another instance may have edited a
        // different project since we loaded.
        for key in dirtyKeys {
            guard let mine = document.notes[key] else {
                onDisk.notes.removeValue(forKey: key)
                continue
            }
            if mine.isEmpty {
                // Don't accumulate a key for every directory the overview has ever rendered.
                onDisk.notes.removeValue(forKey: key)
                document.notes.removeValue(forKey: key)
            } else if (onDisk.notes[key]?.updatedAt ?? .distantPast) < mine.updatedAt {
                onDisk.notes[key] = mine
            }
        }

        do {
            try FileManager.default.createDirectory(
                at: Self.url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let data = try JSONEncoder.projectNotes.encode(onDisk)
            // .atomic = write to a temp file and rename, so a crash mid-write can't truncate notes.
            try data.write(to: Self.url, options: .atomic)
        } catch {
            // Keep the keys dirty so the next edit retries the write.
            Self.logger.error("failed to write projects.json: \(error, privacy: .public)")
            return
        }

        document = onDisk
        dirtyKeys.removeAll()
        lastReadModificationDate = Self.modificationDate()
    }
}

// MARK: - Coders

private extension JSONEncoder {
    /// `.sortedKeys` + `.prettyPrinted` so the file stays readable and diffable by hand — it lives in
    /// Application Support next to a bridge file the user already inspects with `cat`.
    static let projectNotes: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension JSONDecoder {
    static let projectNotes: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
