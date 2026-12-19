import AppKit
import OSLog

/// Custom fork (Slice 7): remembers which Claude Code conversation was running in which tab, so a
/// tab that came back from a restart can put its conversation back too.
///
/// ## The problem this solves
///
/// `window-save-state = always` restores the *tabs* after a shutdown, but a tab is only a shell —
/// the `claude` that was running in it is gone, and its conversation is one of dozens in
/// `claude --resume`'s picker. Measured 2026-09-07: nine sessions died in a single shutdown, and
/// picking the right one for each tab out of that list is the whole chore.
///
/// ## How a tab and a conversation are connected
///
/// Only the `claude` process knows its own session id, so it has to say so while it is alive. A
/// `SessionStart` hook (`~/.claude/hooks/record-tab-session.sh`) writes `tty -> session id` into
/// `~/.claude/tab-sessions.json`. This class reads that file and translates the tty into the fork's
/// own durable `SessionKey`, which is what survives a restart.
///
/// 🔴 **The translation must happen while the tab is alive.** macOS recycles tty numbers: `ttys010`
/// tomorrow is a different tab than `ttys010` today. Storing the tty itself and resolving it later
/// would eventually revive one tab's conversation into another tab — the one failure this feature
/// must never have. So the tty is resolved to a `SessionKey` here, live, and only the key is
/// persisted.
///
/// The hook fails closed for the same reason: a `claude` with no controlling terminal records
/// nothing rather than guessing at an ancestor's tty.
@MainActor
final class ClaudeSessionRegistry {
    static let shared = ClaudeSessionRegistry()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ClaudeSessionRegistry.self))

    /// Written by the `SessionStart` hook. Not in Ghostty's own support directory on purpose —
    /// it is Claude Code's data, and the hook must be able to write it without knowing about us.
    /// A test copy (`KINESIN_DATA`) reads its own, so it never sees, or is seen by, his conversations.
    static let url: URL = KinesinFiles.isTest
        ? KinesinFiles.file("tab-sessions.json")
        : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/tab-sessions.json")

    /// One `claude` seen on one terminal.
    struct Entry: Decodable {
        let sessionID: String
        let pid: Int?
        let cwd: String?
        /// When the hook wrote this entry, local time, `2026-11-24T01:26:12`.
        let updated: String?

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case pid, cwd, updated
        }

        init(sessionID: String, pid: Int?, cwd: String? = nil, updated: String? = nil) {
            self.sessionID = sessionID
            self.pid = pid
            self.cwd = cwd
            self.updated = updated
        }

        var recordedAt: Date? {
            guard let updated else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"   // the hook writes local time, no zone
            return formatter.date(from: updated)
        }

        /// Whether that `claude` is still running. Used to keep the menu from offering to resume a
        /// conversation into the tab that is already having it.
        ///
        /// 🔴 "A process has this pid" is not the question — pids are recycled, and a recycled one
        /// made a dead conversation un-openable. See `ClaudeProcessProbe`.
        var isRunning: Bool { isRunning(lookup: ClaudeProcessProbe.lookup) }

        func isRunning(lookup: ClaudeProcessProbe.Lookup) -> Bool {
            guard let pid, pid > 0, pid <= Int(Int32.max) else { return false }
            return ClaudeProcessProbe.isSameClaude(lookup(pid_t(pid)), recordedAt: recordedAt)
        }
    }

    /// Where a running conversation is: which terminal, and which app that terminal belongs to.
    struct Location: Equatable {
        let tty: String
        let pid: pid_t
        let appPID: pid_t?
        let appName: String?

        var isThisApp: Bool { appPID == getpid() }

        /// "Terminal · ttys000", for the row and for the notice.
        var label: String {
            let app = isThisApp ? "another tab" : (appName ?? "another terminal")
            return "\(app) · \(tty)"
        }
    }

    /// tty name (`ttys010`) -> the last `claude` started on it.
    private var entries: [String: Entry] = [:]

    private var source: DispatchSourceFileSystemObject?
    private var watchedFD: CInt = -1

    // MARK: - Lifecycle

    func start() {
        reload()
        watch()
        sweep()
    }

    /// Re-read the hook's file. Cheap: a handful of entries, only rewritten when a `claude` starts.
    private func reload() {
        guard let data = try? Data(contentsOf: Self.url) else {
            entries = [:]
            return
        }
        do {
            entries = try JSONDecoder().decode([String: Entry].self, from: data)
        } catch {
            // A half-written file is not an error worth shouting about; the hook writes atomically
            // and the next event will bring a good one.
            Self.logger.debug("tab-sessions.json did not decode: \(error, privacy: .public)")
        }
    }

    /// Watch the hook's file so a `claude` started in a tab is recorded immediately, without
    /// polling. This matters for the tab you never leave: focus events would never fire there, and
    /// a shutdown eight hours later would find nothing recorded.
    ///
    /// 🔴 The hook writes atomically (`os.replace`), which swaps the *inode*. The watch therefore
    /// has to be re-armed on `.delete`/`.rename` or it silently goes deaf after the first write.
    private func watch() {
        source?.cancel()
        source = nil
        if watchedFD >= 0 {
            close(watchedFD)
            watchedFD = -1
        }

        let fd = open(Self.url.path, O_EVTONLY)
        guard fd >= 0 else {
            // The file only appears the first time a hook runs. Watch the directory instead so we
            // notice it being created, then switch to watching the file itself.
            watchDirectoryUntilFileAppears()
            return
        }
        watchedFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = src.data
            self.reload()
            self.sweep()
            if flags.contains(.delete) || flags.contains(.rename) {
                self.watch()   // the atomic replace swapped the inode out from under us
            }
        }
        src.resume()
        source = src
    }

    private func watchDirectoryUntilFileAppears() {
        let dir = Self.url.deletingLastPathComponent()
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write],
            queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            guard FileManager.default.fileExists(atPath: Self.url.path) else { return }
            self.reload()
            self.sweep()
            self.watch()
        }
        src.resume()
        source = src
    }

    // MARK: - Recording

    /// Translate every live tab's tty into its `SessionKey` and persist what is running there.
    ///
    /// Called on hook writes, on tab focus, and once more on quit — the last one is what catches
    /// the final, most descriptive tab title before everything goes away.
    func sweep() {
        for window in Self.terminalWindows() {
            record(for: window)
        }
        ClaudeTabSnapshot.shared.refreshSoon()
    }

    func record(for window: TerminalWindow) {
        // Focus moves to a neighbour when a tab closes, so this is also the "a tab just closed" signal.
        ClaudeTabSnapshot.shared.refreshSoon()
        guard let tty = Self.ttyName(of: window),
              let entry = entries[tty],
              entry.isRunning
        else {
            backfillColor(for: window)
            return
        }

        // Custom fork (Slice 9): a coloured tab colours the conversation in it. Only a real colour
        // is written here — an uncoloured tab says nothing, it does not erase. Clearing is the
        // palette's job (`recordColor`), because that is the only place "None" is a decision.
        if window.userTabColor != .none {
            ClaudeSessionColorStore.shared.set(window.userTabColor, for: entry.sessionID)
        }

        let label = Self.label(of: window)

        // Recorded under BOTH keys, deliberately.
        //
        // 🔴 The tab key is what keeps the promise. `SessionKey.resolve` returns a *project* key for
        // a tab that is inside a git root, and two tabs in one repo share it — so keying only that
        // way would offer tab A the conversation that belongs to tab B. The tab key is unique per
        // tab and survives restore, so it is the one that is read first.
        //
        // The project key is still worth writing: it is what lets a brand-new tab that `cd`s into a
        // repo offer that project's last conversation, exactly like session images already do.
        let tabKey = SessionKey.tabPrefix + window.projectNoteID.uuidString
        ProjectNoteStore.shared.recordClaudeSession(
            id: entry.sessionID, label: label, cwd: entry.cwd, for: tabKey)

        let resolved = SessionKey.resolve(for: window)
        if resolved != tabKey {
            ProjectNoteStore.shared.recordClaudeSession(
                id: entry.sessionID, label: label, cwd: entry.cwd, for: resolved)
        }
    }

    /// The palette was used on this tab: give the conversation in it that colour, or clear it on
    /// "None". With no `claude` running, that is the tab's last conversation — recolouring a tab
    /// whose session has ended is still a statement about that session.
    func recordColor(for window: TerminalWindow) {
        let sessionID: String?
        if let tty = Self.ttyName(of: window), let entry = entries[tty], entry.isRunning {
            sessionID = entry.sessionID
        } else {
            let tabKey = SessionKey.tabPrefix + window.projectNoteID.uuidString
            sessionID = ProjectNoteStore.shared.note(for: tabKey).claudeSessions.first?.id
        }
        guard let sessionID else { return }
        ClaudeSessionColorStore.shared.set(window.userTabColor, for: sessionID)
    }

    /// A coloured tab with no `claude` running — the usual state right after a restart restored the
    /// tabs. Its last conversation is the one it was coloured for, so that one gets the colour,
    /// but only if it has none: wherever the conversation is live right now always wins.
    private func backfillColor(for window: TerminalWindow) {
        guard window.userTabColor != .none else { return }
        let tabKey = SessionKey.tabPrefix + window.projectNoteID.uuidString
        guard let last = ProjectNoteStore.shared.note(for: tabKey).claudeSessions.first else { return }
        ClaudeSessionColorStore.shared.setIfAbsent(window.userTabColor, for: last.id)
    }

    // MARK: - Reading

    /// The conversations to offer this tab, newest first.
    ///
    /// This tab's own history wins. Only a tab that has never hosted a conversation falls back to
    /// its project's, which is what makes a fresh tab in a familiar repo useful.
    func sessions(for window: TerminalWindow) -> [ClaudeSessionRef] {
        let tabKey = SessionKey.tabPrefix + window.projectNoteID.uuidString
        let own = ProjectNoteStore.shared.note(for: tabKey).claudeSessions
        if !own.isEmpty { return own }

        let resolved = SessionKey.resolve(for: window)
        guard resolved != tabKey else { return [] }
        return ProjectNoteStore.shared.note(for: resolved).claudeSessions
    }

    /// The conversations that are running somewhere right now. Resuming one of these would attach
    /// a second `claude` to a conversation another tab is still having.
    func runningSessionIDs() -> Set<String> {
        Set(entries.values.filter(\.isRunning).map(\.sessionID))
    }

    /// session id -> where it is running. The hook records `claude` from EVERY terminal app, so
    /// "running" very often means "running in Terminal.app", not in a tab of ours.
    func runningLocations() -> [String: Location] {
        var result: [String: Location] = [:]
        for (tty, entry) in entries where entry.isRunning {
            guard let pid = entry.pid else { continue }
            let appPID = ClaudeProcessProbe.owningApp(of: pid_t(pid))
            let appName = appPID.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
            result[entry.sessionID] = Location(tty: tty, pid: pid_t(pid), appPID: appPID, appName: appName)
        }
        return result
    }

    /// Go to where a running conversation is. In this app that is the exact tab; in another app
    /// the best we can do is bring that app forward.
    ///
    /// Returns whether one of OUR tabs was focused.
    @discardableResult
    func reveal(_ location: Location) -> Bool {
        if location.isThisApp {
            for window in Self.terminalWindows() {
                guard let controller = window.windowController as? BaseTerminalController else { continue }
                for view in Array(controller.surfaceTree) {
                    guard let name = view.surfaceModel?.ttyName,
                          (name as NSString).lastPathComponent == location.tty
                    else { continue }
                    controller.focusSurface(view)
                    return true
                }
            }
            return false
        }
        if let appPID = location.appPID {
            NSRunningApplication(processIdentifier: appPID)?.activate(options: [.activateAllWindows])
        }
        return false
    }

    /// Whether a `claude` is running in this tab right now — in which case there is nothing to
    /// revive and offering to would type a command over a live conversation.
    func hasRunningClaude(in window: TerminalWindow) -> Bool {
        runningEntry(in: window) != nil
    }

    /// Every conversation the hook has seen as a real `claude` on a terminal, running or not.
    func knownSessionIDs() -> Set<String> {
        Set(entries.values.map(\.sessionID))
    }

    /// The `claude` running in this tab right now, if any. Used by `ClaudeTabSnapshot`.
    func runningEntry(in window: TerminalWindow) -> Entry? {
        guard let tty = Self.ttyName(of: window), let entry = entries[tty], entry.isRunning else { return nil }
        return entry
    }

    // MARK: - Helpers

    static func ttyName(of window: TerminalWindow) -> String? {
        guard let controller = window.windowController as? BaseTerminalController else { return nil }
        let surface = controller.focusedSurface ?? Array(controller.surfaceTree).first
        guard let name = surface?.surfaceModel?.ttyName, !name.isEmpty else { return nil }
        // Ghostty reports `/dev/ttys010`; the hook records what `ps` prints, `ttys010`.
        return (name as NSString).lastPathComponent
    }

    /// The directory the tab's shell is in, used to find the conversations Claude Code stored
    /// for it. Unlike `SessionKey.projectRoot` this does not exclude home: `~` is where he starts
    /// `claude`, so it is exactly the directory whose transcripts matter.
    static func workingDirectory(of window: TerminalWindow) -> String? {
        guard let controller = window.windowController as? BaseTerminalController else { return nil }
        let surface = controller.focusedSurface ?? Array(controller.surfaceTree).first
        guard let pwd = surface?.pwd, !pwd.isEmpty else { return nil }
        return (pwd as NSString).standardizingPath
    }

    /// The tab's current title, which for a Claude Code tab is the conversation's own summary —
    /// by far the most useful thing to put in a menu item.
    private static func label(of window: TerminalWindow) -> String? {
        let controller = window.windowController as? BaseTerminalController
        let title = controller?.titleOverride ?? window.title
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func terminalWindows() -> [TerminalWindow] {
        NSApp.windows.compactMap { $0 as? TerminalWindow }
    }
}
