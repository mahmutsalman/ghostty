import AppKit
import OSLog

/// Custom fork: one click puts every Claude tab back — after a shutdown, a crash, or a ⌘W by
/// mistake.
///
/// ## Why this exists
///
/// `window-save-state = always` brings back the *tabs*, but each one is only a shell. Getting the
/// conversations back meant ⌘-right-click → Revive on every tab, or ⌘⇧C and picking each one out of
/// a list of 150. A tab he closed by accident did not come back at all.
///
/// ## What is kept
///
/// The list of tabs that had a `claude` running in them, in tab-bar order: which conversation, in
/// which tab, in which directory. Written to disk within a second of a change — 🔴 a list that only
/// lived in memory would be gone in exactly the moment it is needed.
///
/// ## What "Restore" brings back
///
/// - every conversation that was open when the app last went away (quit, crash, power off), and
/// - every conversation whose tab was closed while it had a COLOUR — until he restores it (his
///   coloured tabs are his working set: "even if I closed some, it should remember"), and
/// - an uncoloured one whose tab was closed in the last `closedGrace`,
/// - minus whatever is running somewhere right now — resuming a live conversation twice is the
///   one thing this must never do.
///
/// A conversation that ended with its tab still open (`/exit`) is not "lost", so it is dropped.
struct ClaudeTabSnapshotModel: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var sessionID: String
        /// `SessionKey.tabPrefix + projectNoteID` — survives a restart, so a restored tab can be
        /// given back its own conversation instead of a duplicate tab being opened next to it.
        var tabKey: String
        var cwd: String?
        var title: String?
        /// Position in the tab bar when last seen; restore reopens in this order.
        var order: Int
        var lastSeenOpen: Date
        /// When its tab was closed. `nil` = it was open the last time anything was seen, which is
        /// what a quit, a crash or a power cut all look like.
        var closedAt: Date?
    }

    /// What one tab is running right now.
    struct Live: Equatable {
        var sessionID: String
        var tabKey: String
        var cwd: String?
        var title: String?
    }

    static let closedGrace: TimeInterval = 30 * 60
    /// A conversation from a previous launch that he never restored stops being offered after a
    /// week. Only the pointer goes — the transcript itself stays in ⌘⇧C.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    var tabs: [Tab] = []

    /// Fold in what is open now.
    ///
    /// - `live`: the tabs running `claude`, in tab-bar order.
    /// - `openTabKeys`: every terminal tab that exists, `claude` or not.
    /// - `seenThisLaunch`: conversations this process has itself watched running. Only those can be
    ///   judged "closed" or "ended": right after a restart nothing is running yet, and that must
    ///   not read as "he closed all of them".
    /// - `colored`: conversations he gave a tab colour. A closed coloured tab is kept until
    ///   restored; an uncoloured one only for `closedGrace`.
    mutating func update(
        live: [Live], openTabKeys: Set<String>, seenThisLaunch: Set<String>,
        colored: Set<String> = [], now: Date
    ) {
        let liveIDs = Set(live.map(\.sessionID))
        let liveTabKeys = Set(live.map(\.tabKey))

        var result: [Tab] = []
        for (index, item) in live.enumerated() {
            result.append(Tab(
                sessionID: item.sessionID, tabKey: item.tabKey, cwd: item.cwd, title: item.title,
                order: index, lastSeenOpen: now, closedAt: nil))
        }

        for var tab in tabs where !liveIDs.contains(tab.sessionID) {
            // A new conversation in the same tab (`/clear`, or a fresh `claude` after a restore)
            // replaces the old one — the tab is showing what he wants it to show.
            if liveTabKeys.contains(tab.tabKey) { continue }

            if seenThisLaunch.contains(tab.sessionID) && tab.closedAt == nil {
                if openTabKeys.contains(tab.tabKey) {
                    continue                       // `claude` ended, tab still open: not lost
                }
                tab.closedAt = now                 // the tab went away with it running
            }

            if Self.isForgotten(tab, colored: colored, now: now) { continue }
            tab.order += live.count                // after the live ones, in their old order
            result.append(tab)
        }

        tabs = result.sorted { $0.order < $1.order }
    }

    /// One restored tab and the last conversation the app recorded for it.
    struct Recorded: Equatable {
        var tabKey: String
        var sessionID: String
        var cwd: String?
        var title: String?
        var recordedAt: Date
    }

    /// Backward compatibility: the first launch of a build that has this feature finds no list,
    /// because the build before it never wrote one. Build it from what the old build DID write:
    /// each tab's last conversation (`projects.json`).
    ///
    /// - `restored`: only the tabs that came back — `projects.json` also remembers dozens of tabs
    ///   closed long ago, and those must not come back.
    /// - `knownToHook`: conversations the `SessionStart` hook saw as a real `claude` on a terminal.
    /// - Two tabs claiming one conversation: the one that recorded it last wins.
    static func seed(restored: [Recorded], knownToHook: Set<String>, now: Date) -> Self {
        var best: [String: (index: Int, item: Recorded)] = [:]
        for (index, item) in restored.enumerated() where knownToHook.contains(item.sessionID) {
            if let current = best[item.sessionID], current.item.recordedAt >= item.recordedAt { continue }
            best[item.sessionID] = (index, item)
        }
        var model = Self()
        model.tabs = best.values.sorted { $0.index < $1.index }.map { entry in
            Tab(sessionID: entry.item.sessionID, tabKey: entry.item.tabKey, cwd: entry.item.cwd,
                title: entry.item.title, order: entry.index, lastSeenOpen: now, closedAt: nil)
        }
        return model
    }

    /// Past the point of being offered: older than a week, or an UNcoloured tab closed more than
    /// `closedGrace` ago. A coloured one is remembered until he restores it.
    static func isForgotten(_ tab: Tab, colored: Set<String>, now: Date) -> Bool {
        if now.timeIntervalSince(tab.lastSeenOpen) > maxAge { return true }
        guard let closedAt = tab.closedAt else { return false }
        if colored.contains(tab.sessionID) { return false }
        return now.timeIntervalSince(closedAt) > closedGrace
    }

    /// What one click should bring back, in tab-bar order.
    func toRestore(running: Set<String>, colored: Set<String> = [], now: Date) -> [Tab] {
        tabs.filter { tab in
            !running.contains(tab.sessionID) && !Self.isForgotten(tab, colored: colored, now: now)
        }
    }
}

@MainActor
final class ClaudeTabSnapshot {
    static let shared = ClaudeTabSnapshot()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ClaudeTabSnapshot.self))

    /// Next to `projects.json` and `claude-session-colors.json`.
    static let url: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/claude-open-tabs.json")

    private var model = ClaudeTabSnapshotModel()
    private var seenThisLaunch: Set<String> = []
    private var pending: DispatchWorkItem?
    private var timer: Timer?

    /// 🔴 Set once the app starts quitting. Shutting down closes tabs and kills every `claude`, and
    /// recording that would turn "everything was open" into "everything was closed".
    private var frozen = false

    /// `bin/restart` kills every `claude` a few seconds BEFORE it quits the app (a live `claude`
    /// would put a confirm dialog in front of the quit). 🔴 Without this the app would see every
    /// conversation "end in an open tab" and drop them all — the restart would empty the list it
    /// exists to survive. The script touches this file first; while it is fresh, nothing is recorded.
    static let restartMarker: URL = url.deletingLastPathComponent()
        .appendingPathComponent("claude-open-tabs.restarting")
    private static let markerLifetime: TimeInterval = 120

    private var isRestarting: Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: Self.restartMarker.path),
              let modified = attributes[.modificationDate] as? Date
        else { return false }
        return Date().timeIntervalSince(modified) < Self.markerLifetime
    }

    /// No list on disk at launch: seed it from the restored tabs once they exist.
    private var needsSeed = false

    /// A restore types `claude --resume` and the hook only reports it running a second or two
    /// later. A second click in that window would open every conversation twice.
    ///
    /// 🔴 Short, and cleared the moment that `claude` is seen running. 2026-12-12: the button went
    /// grey with 7 conversations saved and none running; a long hold here is the one path that
    /// hides conversations that never came back. A click must not cost him the button.
    private var restoredAt: [String: Date] = [:]
    private static let restoreDebounce: TimeInterval = 8

    // MARK: - Trace

    /// `Logger.info` is not kept by macOS, so when the button misbehaved there was no evidence.
    /// Every decision goes to a plain file next to the list: `claude-open-tabs.log`.
    static let logURL: URL = url.deletingLastPathComponent().appendingPathComponent("claude-open-tabs.log")
    private static let logLimit = 500
    private var lastTraced: [String: String] = [:]

    func trace(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let stamped = "\(formatter.string(from: Date())) \(line)\n"
        var lines = ((try? String(contentsOf: Self.logURL, encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        lines.append(String(stamped.dropLast()))
        if lines.count > Self.logLimit { lines.removeFirst(lines.count - Self.logLimit) }
        try? (lines.joined(separator: "\n") + "\n").write(to: Self.logURL, atomically: true, encoding: .utf8)
    }

    /// The same message under the same key is written once, so the 15 s timer does not fill the log.
    private func traceOnChange(_ key: String, _ line: String) {
        guard lastTraced[key] != line else { return }
        lastTraced[key] = line
        trace(line)
    }

    private static func short(_ id: String) -> String { String(id.prefix(8)) }

    /// Conversations he gave a tab colour. Read from `ClaudeSessionColorStore`, never stored twice.
    private func coloredIDs() -> Set<String> {
        Set(model.tabs.map(\.sessionID).filter { ClaudeSessionColorStore.shared.color(for: $0) != nil })
    }

    /// For the menu item's tooltip: what a click would bring back, by title.
    var restorableTitles: [String] {
        candidates().map { $0.title ?? Self.short($0.sessionID) }
    }

    private init() {
        needsSeed = !FileManager.default.fileExists(atPath: Self.url.path)
        load()
    }

    func start() {
        // We are up, so whatever restart left the marker is over.
        try? FileManager.default.removeItem(at: Self.restartMarker)
        // Backstop for changes nothing else announces (a tab closed while another app was focused).
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            Task { @MainActor in ClaudeTabSnapshot.shared.refreshSoon() }
        }
    }

    func freeze() {
        pending?.cancel()
        frozen = true
    }

    /// How many conversations a click would bring back. For the menu item's title.
    var restorableCount: Int {
        candidates().count
    }

    // MARK: - Recording

    /// Coalesce bursts (a tab close fires focus on its neighbour, a hook write fires a sweep).
    func refreshSoon() {
        guard !frozen else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshNow() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    func refreshNow() {
        if frozen { traceOnChange("refresh", "refresh skipped: quitting"); return }
        if isRestarting { traceOnChange("refresh", "refresh skipped: restart marker present"); return }
        seedIfNeeded()
        let live = Self.liveTabs()
        seenThisLaunch.formUnion(live.map(\.sessionID))
        // Seen running: the click that started it no longer needs to hold it.
        for item in live { restoredAt.removeValue(forKey: item.sessionID) }
        var next = model
        next.update(
            live: live,
            openTabKeys: Set(Self.orderedTabs().map(Self.tabKey(of:))),
            seenThisLaunch: seenThisLaunch,
            colored: coloredIDs(),
            now: Date())
        guard next != model else { return }

        let before = Dictionary(model.tabs.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(next.tabs.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, tab) in after where before[id] == nil {
            trace("added \(Self.short(id)) \"\(tab.title ?? "")\"")
        }
        for (id, tab) in after where tab.closedAt != nil && before[id]?.closedAt == nil {
            trace("tab closed \(Self.short(id)) \"\(tab.title ?? "")\"\(coloredIDs().contains(id) ? " (coloured, kept)" : " (kept 30 min)")")
        }
        for (id, tab) in before where after[id] == nil {
            trace("dropped \(Self.short(id)) \"\(tab.title ?? "")\"")
        }
        model = next
        save()
    }

    // MARK: - Restoring

    private func candidates() -> [ClaudeTabSnapshotModel.Tab] {
        seedIfNeeded()
        let now = Date()
        restoredAt = restoredAt.filter { now.timeIntervalSince($0.value) < Self.restoreDebounce }
        let runningNow = ClaudeSessionRegistry.shared.runningSessionIDs()
        let colored = coloredIDs()
        let result = model.toRestore(running: runningNow.union(restoredAt.keys), colored: colored, now: now)

        // Why each saved conversation is or is not offered — the evidence the first bug lacked.
        let offered = Set(result.map(\.sessionID))
        let reasons = model.tabs.map { tab -> String in
            let id = Self.short(tab.sessionID)
            if offered.contains(tab.sessionID) { return "\(id)=offer" }
            if runningNow.contains(tab.sessionID) { return "\(id)=running" }
            if restoredAt[tab.sessionID] != nil { return "\(id)=just-clicked" }
            return "\(id)=forgotten"
        }
        traceOnChange("count", "offer \(result.count) of \(model.tabs.count): \(reasons.joined(separator: " "))")
        return result
    }

    /// Bring every lost conversation back. A tab that came back from a restart and is sitting at an
    /// idle prompt gets its own conversation; everything else opens as a new tab.
    ///
    /// Returns how many were opened.
    @discardableResult
    func restoreAll() -> Int {
        refreshNow()
        let tabs = candidates()
        trace("restore clicked: \(tabs.count) to bring back")
        guard !tabs.isEmpty else {
            NSSound.beep()
            return 0
        }

        let byKey = Dictionary(
            Self.orderedTabs().map { (Self.tabKey(of: $0), $0) },
            uniquingKeysWith: { first, _ in first })

        var opened = 0
        for tab in tabs {
            let target: ClaudeSessionResume.Target
            if let window = byKey[tab.tabKey], Self.isIdleShell(window) {
                target = .tab(window)
            } else {
                target = .newTab
            }
            let started = ClaudeSessionResume.resumeInTab(
                sessionID: tab.sessionID, workingDirectory: tab.cwd, in: target)
            let ok = started != nil
            if let started {
                // Home-folder trust is never saved by Claude Code, so each resumed conversation
                // asks again. Answer it — only there, only for the folder it ran in.
                ClaudeTrustAutoAnswer.watch(started, folder: tab.cwd, label: Self.short(tab.sessionID))
            }
            var place = "new tab"
            if case .tab = target { place = "idle tab" }
            trace("  \(Self.short(tab.sessionID)) \"\(tab.title ?? "")\" -> \(place): \(ok ? "ok" : "FAILED")")
            if ok {
                restoredAt[tab.sessionID] = Date()
                opened += 1
            }
        }
        Self.logger.info("restored \(opened, privacy: .public) of \(tabs.count, privacy: .public) Claude tabs")
        return opened
    }

    private func seedIfNeeded() {
        guard needsSeed else { return }
        let tabs = Self.orderedTabs()
        guard !tabs.isEmpty else { return }   // window restoration has not happened yet
        needsSeed = false

        let restored: [ClaudeTabSnapshotModel.Recorded] = tabs.compactMap { window in
            let key = Self.tabKey(of: window)
            guard let last = ProjectNoteStore.shared.note(for: key).claudeSessions.first else { return nil }
            return .init(tabKey: key, sessionID: last.id, cwd: last.cwd, title: last.label,
                         recordedAt: last.recordedAt)
        }
        model = ClaudeTabSnapshotModel.seed(
            restored: restored,
            knownToHook: ClaudeSessionRegistry.shared.knownSessionIDs(),
            now: Date())
        trace("seeded \(model.tabs.count) from \(tabs.count) restored tabs (\(restored.count) had a recorded conversation)")
        Self.logger.info("seeded \(self.model.tabs.count, privacy: .public) Claude tabs from the previous build")
        save()
    }

    // MARK: - Reading the tab bar

    /// Every terminal tab, in the order he sees them: window by window, tab by tab.
    static func orderedTabs() -> [TerminalWindow] {
        var result: [TerminalWindow] = []
        var seen = Set<ObjectIdentifier>()
        let windows = NSApp.windows.compactMap { $0 as? TerminalWindow }
            .sorted { $0.windowNumber < $1.windowNumber }
        for window in windows where !seen.contains(ObjectIdentifier(window)) {
            let group = window.tabGroup?.windows.compactMap { $0 as? TerminalWindow } ?? [window]
            for tab in group where !seen.contains(ObjectIdentifier(tab)) {
                seen.insert(ObjectIdentifier(tab))
                result.append(tab)
            }
        }
        return result
    }

    private static func liveTabs() -> [ClaudeTabSnapshotModel.Live] {
        orderedTabs().compactMap { window in
            guard let entry = ClaudeSessionRegistry.shared.runningEntry(in: window) else { return nil }
            let controller = window.windowController as? BaseTerminalController
            let title = (controller?.titleOverride ?? window.title)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(
                sessionID: entry.sessionID,
                tabKey: tabKey(of: window),
                cwd: entry.cwd ?? ClaudeSessionRegistry.workingDirectory(of: window),
                title: title.isEmpty ? nil : title)
        }
    }

    static func tabKey(of window: TerminalWindow) -> String {
        SessionKey.tabPrefix + window.projectNoteID.uuidString
    }

    /// Only type into a tab whose foreground program is a plain shell. Anything else (an editor, a
    /// `less`, a running build) would receive `claude --resume …` as text.
    private static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "nu", "login"]

    private static func isIdleShell(_ window: TerminalWindow) -> Bool {
        guard !ClaudeSessionRegistry.shared.hasRunningClaude(in: window),
              let controller = window.windowController as? BaseTerminalController,
              let surface = controller.focusedSurface ?? Array(controller.surfaceTree).first,
              let pid = surface.surfaceModel?.foregroundPID,
              let process = ClaudeProcessProbe.lookup(pid_t(pid))
        else { return false }
        var name = process.name
        if name.hasPrefix("-") { name.removeFirst() }   // login shells: `-zsh`
        return shells.contains(name)
    }

    // MARK: - Disk

    private func load() {
        guard let data = try? Data(contentsOf: Self.url) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            model = try decoder.decode(ClaudeTabSnapshotModel.self, from: data)
        } catch {
            Self.logger.error("claude-open-tabs.json did not decode: \(error, privacy: .public)")
        }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(model)
            try FileManager.default.createDirectory(
                at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: Self.url, options: .atomic)
        } catch {
            Self.logger.error("could not write claude-open-tabs.json: \(error, privacy: .public)")
        }
    }
}
