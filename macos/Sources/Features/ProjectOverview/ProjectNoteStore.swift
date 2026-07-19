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

    /// Memoized `pwd` → project key. The `.git` walk is cheap but it runs for every card on every
    /// open, and a terminal's pwd rarely changes.
    private var keyCache = [String: String]()

    private init() {
        reloadIfChangedOnDisk(force: true)
    }

    // MARK: - Keys

    /// Resolve a terminal's working directory to the key its note is stored under.
    ///
    /// A tab is rarely sitting at a project's root — you're in `app/models`, `src/`, `docs/`. Keying
    /// on the literal cwd would scatter one project's notes across a dozen entries and none of them
    /// would be the one you wrote. So we walk up to the nearest ancestor containing a `.git` entry
    /// and use that: one project, one note, wherever in the tree the tab happens to be.
    ///
    /// Directories outside any git repository fall back to their own canonicalized path.
    ///
    /// Returns `nil` when there is no usable working directory. An empty `pwd` is not an oversight:
    /// a program can report an empty OSC 7 to say "I explicitly do not know my cwd", and Ghostty
    /// propagates that as `""`. We treat that identically to `nil` and persist nothing, rather than
    /// inventing a junk key.
    static func key(forPwd pwd: String?) -> String? {
        guard let pwd, !pwd.isEmpty else { return nil }
        return shared.resolveKey(forPwd: pwd)
    }

    private func resolveKey(forPwd pwd: String) -> String? {
        if let cached = keyCache[pwd] { return cached }

        let canonical = URL(fileURLWithPath: pwd)
            .resolvingSymlinksInPath()
            .standardizedFileURL

        // Guard against a pwd that no longer exists (the directory was deleted out from under the
        // shell). Persisting a note for it is harmless but pointless.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return nil }

        let resolved = Self.gitRoot(startingAt: canonical) ?? canonical
        keyCache[pwd] = resolved.path
        return resolved.path
    }

    /// Walk up from `directory` looking for a `.git` entry. Pure filesystem, no subprocess.
    ///
    /// `.git` is checked with `fileExists` rather than `isDirectory` on purpose: in a git worktree or
    /// a submodule, `.git` is a *file* containing a `gitdir:` pointer, and those are still project
    /// roots as far as the user is concerned.
    private static func gitRoot(startingAt directory: URL) -> URL? {
        var current = directory
        // Bounded so a pathological path can't spin: no real checkout is 64 levels deep.
        for _ in 0..<64 {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return current
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break } // hit "/"
            current = parent
        }
        return nil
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
            return try JSONDecoder.projectNotes.decode(ProjectNoteDocument.self, from: data)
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
