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
        /// Which window it was in (`TabLayoutModel` naming) and where that window was. Optional:
        /// a list written before windows were recorded still decodes, and restores as before.
        var windowID: String? = nil
        var windowFrame: String? = nil
        /// The launch (see `launch`) in which `claude` was last seen running in it. `nil` = written
        /// before launches were counted.
        var ranInLaunch: Int? = nil
    }

    /// What one tab is running right now.
    struct Live: Equatable {
        var sessionID: String
        var tabKey: String
        var cwd: String?
        var title: String?
        var windowID: String? = nil
        var windowFrame: String? = nil
    }

    static let closedGrace: TimeInterval = 30 * 60
    /// A conversation from a previous launch that he never restored stops being offered after a
    /// week. Only the pointer goes — the transcript itself stays in ⌘⇧C.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    var tabs: [Tab] = []
    /// Which launch of the app last wrote this list. Each launch is the one before it plus one.
    var launch: Int? = nil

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
        colored: Set<String> = [], launch: Int? = nil, now: Date
    ) {
        let liveIDs = Set(live.map(\.sessionID))
        let liveTabKeys = Set(live.map(\.tabKey))

        // 🔴 2026-12-22: a shutdown stopped `claude` in four tabs a moment before it closed them, and each
        // looked like him typing `/exit`: all four were dropped and came back as empty `~` tabs. He does not
        // end two conversations in the same few seconds; the system does. Several at once = keep them all.
        let endedInOpenTabs = tabs.filter { tab in
            !liveIDs.contains(tab.sessionID) && !liveTabKeys.contains(tab.tabKey)
                && seenThisLaunch.contains(tab.sessionID) && tab.closedAt == nil
                && openTabKeys.contains(tab.tabKey)
        }
        let severalStoppedAtOnce = endedInOpenTabs.count >= 2

        var result: [Tab] = []
        for (index, item) in live.enumerated() {
            result.append(Tab(
                sessionID: item.sessionID, tabKey: item.tabKey, cwd: item.cwd, title: item.title,
                order: index, lastSeenOpen: now, closedAt: nil,
                windowID: item.windowID, windowFrame: item.windowFrame, ranInLaunch: launch))
        }

        for var tab in tabs where !liveIDs.contains(tab.sessionID) {
            // A new conversation in the same tab (`/clear`, or a fresh `claude` after a restore)
            // replaces the old one — the tab is showing what he wants it to show.
            if liveTabKeys.contains(tab.tabKey) { continue }

            if seenThisLaunch.contains(tab.sessionID) && tab.closedAt == nil {
                if openTabKeys.contains(tab.tabKey) {
                    // `claude` ended, tab still open: not lost. Unless several did at once (above).
                    if !severalStoppedAtOnce { continue }
                } else {
                    tab.closedAt = now             // the tab went away with it running
                }
            }

            if Self.isForgotten(tab, colored: colored, now: now) { continue }
            // 🔴 2026-12-16: "Bring My Last Tabs" means what was RUNNING when the app last went away.
            // A tab that was only offered through a whole launch and never taken (its tab came back
            // empty and he left it) is not his last tab. Without this, every restart carried it
            // forward again and one click resumed six conversations he had walked away from.
            // 🔴 Same day, second scar: a list written before launches were counted is launch 0 —
            // kept for the one launch that upgrades, then gone. And a tab closed in one launch is
            // offered through the next one only, never forever.
            if let current = launch, (tab.ranInLaunch ?? 0) < current - 1 {
                continue
            }
            tab.order += live.count                // after the live ones, in their old order
            result.append(tab)
        }

        tabs = result.sorted { $0.order < $1.order }
        // 🔴 2026-12-17: a launch counts only once a conversation has run in it (or he clicked restore,
        // see `markRestored`). Ghostty opens by itself after a reboot; if the power goes again before
        // he is back at the desk, that launch must not use up the one chance his tabs have.
        if let launch, !live.isEmpty { self.launch = launch }
    }

    /// He asked for these back and their tabs opened: they are his open tabs from this moment, even if
    /// `claude` has not reported itself running yet.
    ///
    /// 🔴 2026-12-17: the CamReel conversation was restored at 15:58, never reported running, and the
    /// 16:34 reboot dropped it as "did not run last launch". Its tab came back as an empty shell.
    mutating func markRestored(_ sessionIDs: Set<String>, launch: Int, now: Date) {
        for index in tabs.indices where sessionIDs.contains(tabs[index].sessionID) {
            tabs[index].ranInLaunch = launch
            tabs[index].closedAt = nil
            tabs[index].lastSeenOpen = now
        }
        if !sessionIDs.isEmpty { self.launch = launch }
    }

    /// What is worth a disk write: everything except the clock and the spinner in a Claude title.
    var content: Self {
        var copy = self
        for index in copy.tabs.indices {
            copy.tabs[index].lastSeenOpen = .distantPast
            copy.tabs[index].title = Self.steadyTitle(copy.tabs[index].title)
        }
        return copy
    }

    /// "◐ rounds" and "✳ rounds" are the same title: Claude animates the first character.
    static func steadyTitle(_ title: String?) -> String? {
        title.map { String($0.drop { !$0.isLetter && !$0.isNumber && $0 != "~" && $0 != "/" }) }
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
    static let url: URL = KinesinFiles.file("claude-open-tabs.json")

    private var model = ClaudeTabSnapshotModel()

    /// Every tab, `claude` or not, and the window it was in. See `TabLayoutModel`.
    static let layoutURL: URL = url.deletingLastPathComponent().appendingPathComponent("tab-layout.json")
    private var layout = TabLayoutModel()
    private var layoutSeen: Set<String> = []
    private var seenThisLaunch: Set<String> = []
    private var pending: DispatchWorkItem?
    private var timer: Timer?

    static let autosaveInterval: TimeInterval = 5
    /// When the open tabs were last compared with the disk and found, or made, the same.
    private(set) var autosavedAt: Date?
    /// What is on disk now. `nil` after a failed write, so the next autosave tries again.
    private var written: ClaudeTabSnapshotModel?
    private var writtenAt = Date.distantPast
    private var layoutOnDisk = true
    /// Nothing changed: still write now and then, so `lastSeenOpen` on disk stays roughly true.
    private static let idleWriteInterval: TimeInterval = 10 * 60

    /// For the right-click menu: is autosave really working?
    var autosaveLine: String {
        guard let autosavedAt else { return "⚠️ Not saved yet" }
        let time = autosavedAt.formatted(date: .omitted, time: .shortened)
        let late = Date().timeIntervalSince(autosavedAt) > 60
        return late ? "⚠️ Autosave is failing (last good: \(time))" : "✓ Saved automatically (\(time))"
    }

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

    /// The same message under the same key is written once, so the 5 s timer does not fill the log.
    private func traceOnChange(_ key: String, _ line: String) {
        guard lastTraced[key] != line else { return }
        lastTraced[key] = line
        trace(line)
    }

    private static func short(_ id: String) -> String { String(id.prefix(8)) }

    /// Conversations he gave a tab colour. Read from `ClaudeSessionColorStore`, never stored twice.
    private func coloredIDs() -> Set<String> {
        Set(model.tabs.map(\.sessionID).filter { ClaudeSessionColorStore.shared.color(for: $0) != nil })
            .union(pinned)
    }

    // MARK: - Save These Tabs Now (his ask 2026-12-16)

    /// "a button … so that the current window's tabs will be saved as last tabs … manually, just to make sure".
    /// The list is already recorded on its own; this records it NOW and PINS every conversation open now: a
    /// pinned one is kept like a coloured tab (never dropped 30 min after its tab closes), until the next
    /// "Save These Tabs Now" or "Forget Last Tabs". On disk, so it survives the restart it exists for.
    static let pinnedURL: URL = url.deletingLastPathComponent().appendingPathComponent("claude-pinned-tabs.json")
    private(set) var pinned: Set<String> = {
        guard let d = try? Data(contentsOf: pinnedURL), let ids = try? JSONDecoder().decode([String].self, from: d) else { return [] }
        return Set(ids)
    }()
    private(set) var savedAt: Date? = (try? FileManager.default.attributesOfItem(atPath: pinnedURL.path))?[.modificationDate] as? Date

    /// Returns how many tabs are now saved (conversations + plain tabs).
    @discardableResult
    func saveNow() -> Int {
        refreshNow()
        pinned = Set(Self.liveTabs().map(\.sessionID))
        do {
            try JSONEncoder().encode(pinned.sorted()).write(to: Self.pinnedURL, options: .atomic)
            savedAt = Date()
        } catch { Self.logger.error("could not save pinned tabs: \(error.localizedDescription, privacy: .public)") }
        save()
        saveLayout()
        trace("save-now clicked: \(pinned.count) conversations pinned, \(layout.tabs.count) tabs in the layout")
        TabSidebar.setNeedsRefresh()
        return layout.tabs.count
    }

    /// The name a conversation's tab had when last seen.
    func savedTitle(_ id: String) -> String? { model.tabs.first { $0.sessionID == id }?.title }

    /// For the menu item's tooltip: what a click would bring back, by title.
    var restorableTitles: [String] {
        shownPlan().flatMap { window in
            window.items.map { $0.title ?? $0.sessionID.map(Self.short) ?? $0.cwd ?? "tab" }
        }
    }

    private init() {
        needsSeed = !DurableFile.exists(Self.url)
        load()
        loadLayout()
        thisLaunch = (model.launch ?? 0) + 1
    }

    /// This process's launch number: one more than whichever launch last wrote the list.
    private var thisLaunch = 1

    func start() {
        // We are up, so whatever restart left the marker is over.
        try? FileManager.default.removeItem(at: Self.restartMarker)
        // The autosave (his ask 2026-12-17: "automatically save it in 5 seconds"). Straight to
        // `refreshNow`: a burst of `refreshSoon` calls keeps pushing its own deadline back.
        timer = Timer.scheduledTimer(withTimeInterval: Self.autosaveInterval, repeats: true) { _ in
            Task { @MainActor in ClaudeTabSnapshot.shared.refreshNow() }
        }
    }

    func freeze() {
        pending?.cancel()
        frozen = true
    }

    /// How many windows the tabs came from, for "Bring Back as N Windows".
    var restorableWindowCount: Int {
        plan().filter { !$0.items.isEmpty }.count
    }

    /// How many tabs a click would bring back, conversations and plain tabs. For the menu item.
    var restorableCount: Int {
        shownPlan().reduce(0) { $0 + $1.items.count }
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
        refreshLayout()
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
            launch: thisLaunch,
            now: Date())
        defer { if written != nil && layoutOnDisk { autosavedAt = Date() } }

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
        // Only a real change is worth forcing to the disk every 5 s.
        if written?.content != next.content || Date().timeIntervalSince(writtenAt) > Self.idleWriteInterval {
            save()
        }
    }

    // MARK: - Restoring

    private func candidates() -> [ClaudeTabSnapshotModel.Tab] {
        seedIfNeeded()
        let now = Date()
        restoredAt = restoredAt.filter { now.timeIntervalSince($0.value) < Self.restoreDebounce }
        let runningNow = ClaudeSessionRegistry.shared.runningSessionIDs()
        let colored = coloredIDs()
        let onTheirWay = ClaudeResumeQueue.shared.pending
        let result = model.toRestore(
            running: runningNow.union(restoredAt.keys).union(onTheirWay), colored: colored, now: now)

        // Why each saved conversation is or is not offered — the evidence the first bug lacked.
        let offered = Set(result.map(\.sessionID))
        let reasons = model.tabs.map { tab -> String in
            let id = Self.short(tab.sessionID)
            if offered.contains(tab.sessionID) { return "\(id)=offer" }
            if runningNow.contains(tab.sessionID) { return "\(id)=running" }
            if onTheirWay.contains(tab.sessionID) { return "\(id)=on-its-way" }
            if restoredAt[tab.sessionID] != nil { return "\(id)=just-clicked" }
            return "\(id)=forgotten"
        }
        traceOnChange("count", "offer \(result.count) of \(model.tabs.count): \(reasons.joined(separator: " "))")
        return result
    }

    /// The same for the buttons. Every tab draws its own banner and asks at the same moment, and each answer looks up
    /// every saved process: with 16 tabs that was most of the work of a refresh.
    private func shownPlan() -> [TabRestorePlan.Window] {
        if bringing { return [] }
        if let shown, Date().timeIntervalSince(shown.at) < 0.3 { return shown.plan }
        let fresh = plan()
        shown = (Date(), fresh)
        return fresh
    }
    private var shown: (at: Date, plan: [TabRestorePlan.Window])?
    /// The tabs of one click are being opened right now.
    private var bringing = false

    /// What a click would open, window by window.
    private func plan() -> [TabRestorePlan.Window] {
        TabRestorePlan.make(
            claude: candidates(),
            layout: layout.tabs,
            openTabKeys: Set(Self.orderedTabs().map(Self.tabKey(of:))))
    }

    /// Bring back every lost tab, INTO THE WINDOW IT WAS IN. Three windows of tabs come back as
    /// three windows, in their old order, with their colours and folders.
    ///
    /// - a window that is already open (Ghostty restored it, or one of its tabs survived) gets its
    ///   missing tabs back at its end;
    /// - a window that is gone is rebuilt as a new window, where it was on screen;
    /// - a conversation whose tab is open at an idle prompt gets typed back into that tab;
    ///   anything else opens as a new tab.
    ///
    /// The tabs open here, one after the other, each at a plain prompt. Their conversations start in `ClaudeResumeQueue`.
    func restoreAll(separateWindows: Bool = false) {
        guard !bringing else { return }
        refreshNow()
        let windows = plan()
        let total = windows.reduce(0) { $0 + $1.items.count }
        trace("restore clicked: \(total) tabs in \(windows.count) windows, \(separateWindows ? "as separate windows" : "all into one window")")
        guard total > 0 else {
            NSSound.beep()
            return
        }
        // Before anything can go wrong: these are his open tabs again, all of them. If the app dies half way, the rest
        // is still offered next time.
        model.markRestored(Set(windows.flatMap { $0.items.compactMap(\.sessionID) }), launch: thisLaunch, now: Date())
        layout.markRestored(Set(windows.flatMap { $0.items.map(\.tabKey) }), launch: thisLaunch)
        save()
        saveLayout()
        bringing = true
        Task { @MainActor in
            await open(windows, total: total, rebuildWindows: separateWindows)
            bringing = false
            shown = nil
            TabSidebar.setNeedsRefresh()
        }
    }

    private func open(_ windows: [TabRestorePlan.Window], total: Int, rebuildWindows: Bool) async {
        let began = Date()
        let open = Self.orderedTabs()
        let byKey = Dictionary(open.map { (Self.tabKey(of: $0), $0) }, uniquingKeysWith: { a, _ in a })
        // Each open tab's window, under the name the layout uses for it now.
        let windowOf = Dictionary(
            layout.tabs.compactMap { tab in byKey[tab.tabKey].map { (tab.windowID, $0) } },
            uniquingKeysWith: { a, _ in a })

        // 🔴 2026-12-16, his rule: ONE window unless he asks for more. A click once opened four
        // windows. Tabs whose own window is open still go home; everything else goes into one
        // window — the one in front. Separate windows only from "Bring Back as N Windows".
        // The empty window Ghostty opens on launch: closed once the real tabs are back.
        let starter = Self.untouchedStarterTab(open, remembered: windows)
        // One-window mode: the window everything without a home goes into.
        var oneWindow: TerminalWindow?

        var opened = 0
        var consumed = Set<String>()
        var first: TerminalWindow?
        for window in windows {
            // The tab new tabs are added after. `nil` = this window has to be rebuilt.
            var last: TerminalWindow?
            if window.windowID.isEmpty {
                let front = oneWindow ?? (TerminalController.preferredParent?.window as? TerminalWindow)
                last = (front?.tabGroup?.windows.last as? TerminalWindow) ?? front
            } else if let anchor = windowOf[window.windowID]
                        ?? window.items.lazy.compactMap({ byKey[$0.tabKey] }).first {
                last = (anchor.tabGroup?.windows.last as? TerminalWindow) ?? anchor
            }
            let homeless = last == nil || window.windowID.isEmpty
            if last == nil && !rebuildWindows {
                let front = oneWindow ?? (TerminalController.preferredParent?.window as? TerminalWindow)
                last = (front?.tabGroup?.windows.last as? TerminalWindow) ?? front
            }
            var rebuilt: TerminalWindow?
            trace(" window \(Self.short(window.windowID)): \(window.items.count) tabs -> \(last == nil ? "new window" : "existing window")")

            for item in window.items {
                if frozen { return }                                  // he is quitting
                // He closed the tab the next one would go after.
                if let gone = last, !NSApp.windows.contains(gone) {
                    last = (TerminalController.preferredParent?.window as? TerminalWindow)
                        .map { ($0.tabGroup?.windows.last as? TerminalWindow) ?? $0 }
                }
                let placed: TerminalWindow?
                var place: String
                if let existing = byKey[item.tabKey] {
                    // Its tab is open: only a conversation can be missing from it.
                    guard let sessionID = item.sessionID else { continue }
                    let target: ClaudeSessionResume.Target =
                        Self.isIdleShell(existing) ? .tab(existing) : .tabBehind(existing)
                    place = Self.isIdleShell(existing) ? "its idle tab" : "tab next to it"
                    placed = ClaudeSessionResume.resumeInTab(
                        sessionID: sessionID, workingDirectory: item.cwd, in: target)
                    if case .tabBehind = target, let placed { last = placed }
                } else {
                    if let sessionID = item.sessionID {
                        placed = ClaudeSessionResume.resumeInTab(
                            sessionID: sessionID, workingDirectory: item.cwd,
                            in: last.map { .tabBehind($0) } ?? .newWindow)
                    } else {
                        placed = ClaudeSessionResume.openShell(directory: item.cwd, after: last)
                    }
                    place = last == nil ? "new window" : "new tab"
                    if let placed {
                        if last == nil { rebuilt = placed }
                        last = placed
                    }
                }

                guard let placed else {
                    trace("  \(Self.label(item)) -> \(place): FAILED")
                    continue
                }
                // His colour on the tab, unless the conversation already brought its own back.
                if let raw = item.color, let color = TerminalTabColor(rawValue: raw),
                   color != .none, placed.userTabColor == .none {
                    placed.setUserTabColor(color)
                }
                // A rebuilt tab gets its OLD identity back: its images, notes and colour are keyed
                // by it, and next time it is "the same tab" again, not a stranger.
                if byKey[item.tabKey] == nil,
                   item.tabKey.hasPrefix(SessionKey.tabPrefix),
                   let id = UUID(uuidString: String(item.tabKey.dropFirst(SessionKey.tabPrefix.count))),
                   !open.contains(where: { $0.projectNoteID == id }) {
                    placed.projectNoteID = id
                    SessionBackgroundController.shared.apply(to: placed, force: true)
                }
                if let sessionID = item.sessionID { restoredAt[sessionID] = Date() }
                if first == nil { first = placed }
                if byKey[item.tabKey] == nil { consumed.insert(item.tabKey) }
                opened += 1
                trace("  \(Self.label(item)) -> \(place): ok")
                // Let the window draw the tab before the next one: the app stays alive while they come.
                try? await Task.sleep(nanoseconds: 50_000_000)
            }

            if !rebuildWindows, homeless, oneWindow == nil { oneWindow = last }

            // Put a rebuilt window back where it was. After the cascade, which runs a tick later.
            if let rebuilt, let frameString = window.frame {
                let frame = NSRectFromString(frameString)
                if frame.width > 100, frame.height > 100 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        rebuilt.setFrame(frame, display: true)
                    }
                }
            }
        }

        if let starter, opened > 0, Self.isIdleShell(starter) {
            trace(" closing the empty starting tab")
            // The tabs opened behind it. If he is still looking at it, go to the first one.
            if let first, first.tabGroup?.selectedWindow === starter { TabSidebar.show(first) }
            (starter.windowController as? TerminalController)?.closeTab(nil)
        }

        // A second tab with a conversation that just came back is dropped, not offered as an empty one.
        let now = Date()
        let back = Set(windows.flatMap { $0.items.compactMap(\.sessionID) })
        let placedKeys = Set(windows.flatMap { $0.items.map(\.tabKey) })
        for tab in model.tabs where back.contains(tab.sessionID) && !placedKeys.contains(tab.tabKey) && byKey[tab.tabKey] == nil {
            trace(" \(Self.short(tab.sessionID)) \"\(tab.title ?? "")\": its second tab stays closed, one conversation runs in one tab")
            consumed.insert(tab.tabKey)
        }

        // The old keys now live on under new tabs: never offer them again.
        layout.forget(consumed)
        saveLayout()
        trace(String(format: " %d of %d tabs open after %.1f s", opened, total, now.timeIntervalSince(began)))
    }

    /// "Forget Last Tabs": keep only what is open and running right now. Nothing else is offered
    /// until the app next goes away. Only the pointers go; every transcript stays in ⌘⇧C.
    func forgetAll() {
        refreshNow()
        let running = ClaudeSessionRegistry.shared.runningSessionIDs()
        let before = model.tabs.count
        model.tabs.removeAll { !running.contains($0.sessionID) }
        let open = Set(Self.orderedTabs().map(Self.tabKey(of:)))
        layout.tabs.removeAll { !open.contains($0.tabKey) }
        restoredAt = [:]
        pinned = []; try? FileManager.default.removeItem(at: Self.pinnedURL); savedAt = nil
        save()
        saveLayout()
        trace("forget clicked: kept \(model.tabs.count) running of \(before)")
        TabSidebar.setNeedsRefresh()
    }

    /// The single empty tab of a fresh launch, if that is all that is open and it is not one of
    /// the tabs being brought back.
    private static func untouchedStarterTab(
        _ open: [TerminalWindow], remembered: [TabRestorePlan.Window]
    ) -> TerminalWindow? {
        guard open.count == 1, let tab = open.first, isIdleShell(tab) else { return nil }
        let keys = Set(remembered.flatMap { $0.items.map(\.tabKey) })
        return keys.contains(tabKey(of: tab)) ? nil : tab
    }

    private static func label(_ item: TabRestorePlan.Item) -> String {
        let id = item.sessionID.map(short) ?? "shell"
        return "\(id) \"\(item.title ?? item.cwd ?? "")\""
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

    /// Every open tab with its window's name and frame, in order. See `TabLayoutModel`.
    static func placedTabs() -> [(tab: TerminalWindow, windowID: String, frame: String)] {
        var result: [(tab: TerminalWindow, windowID: String, frame: String)] = []
        var seen = Set<ObjectIdentifier>()
        let windows = NSApp.windows.compactMap { $0 as? TerminalWindow }
            .sorted { $0.windowNumber < $1.windowNumber }
        for window in windows where !seen.contains(ObjectIdentifier(window)) {
            let group = window.tabGroup?.windows.compactMap { $0 as? TerminalWindow } ?? [window]
            guard let first = group.first else { continue }
            let windowID = tabKey(of: first)
            let frame = NSStringFromRect((window.tabGroup?.selectedWindow ?? window).frame)
            for tab in group where !seen.contains(ObjectIdentifier(tab)) {
                seen.insert(ObjectIdentifier(tab))
                result.append((tab, windowID, frame))
            }
        }
        return result
    }

    private static func title(of window: TerminalWindow) -> String? {
        let controller = window.windowController as? BaseTerminalController
        let title = (controller?.titleOverride ?? window.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    /// Record every open tab's window, folder, title and colour.
    private func refreshLayout() {
        let now = Date()
        let live = Self.placedTabs().enumerated().map { index, placed in
            TabLayoutModel.Tab(
                tabKey: Self.tabKey(of: placed.tab),
                windowID: placed.windowID,
                windowFrame: placed.frame,
                order: index,
                cwd: ClaudeSessionRegistry.workingDirectory(of: placed.tab),
                title: Self.title(of: placed.tab),
                color: placed.tab.userTabColor == .none ? nil : placed.tab.userTabColor.rawValue,
                lastSeenOpen: now)
        }
        layoutSeen.formUnion(live.map(\.tabKey))
        var next = layout
        next.update(live: live, seenThisLaunch: layoutSeen, launch: thisLaunch, now: now)
        // `lastSeenOpen` moves every refresh; only write when something he would notice changed.
        let shape = { (model: TabLayoutModel) in
            model.tabs.map { "\($0.tabKey)|\($0.windowID)|\($0.order)|\($0.cwd ?? "")|\($0.color ?? 0)|\($0.windowFrame ?? "")|\(ClaudeTabSnapshotModel.steadyTitle($0.title) ?? "")" }
        }
        let changed = shape(next) != shape(layout)
        layout = next
        if changed || !layoutOnDisk {
            let windows = Set(next.tabs.map(\.windowID)).count
            traceOnChange("layout", "layout: \(next.tabs.count) tabs in \(windows) windows")
            saveLayout()
        }
    }

    private static func liveTabs() -> [ClaudeTabSnapshotModel.Live] {
        placedTabs().compactMap { placed in
            let window = placed.tab
            guard let entry = ClaudeSessionRegistry.shared.runningEntry(in: window) else { return nil }
            let controller = window.windowController as? BaseTerminalController
            let title = (controller?.titleOverride ?? window.title)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(
                sessionID: entry.sessionID,
                tabKey: tabKey(of: window),
                cwd: entry.cwd ?? ClaudeSessionRegistry.workingDirectory(of: window),
                title: title.isEmpty ? nil : title,
                windowID: placed.windowID,
                windowFrame: placed.frame)
        }
    }

    static func tabKey(of window: TerminalWindow) -> String {
        SessionKey.tabPrefix + window.projectNoteID.uuidString
    }

    /// Only type into a tab whose foreground program is a plain shell. Anything else (an editor, a
    /// `less`, a running build) would receive `claude --resume …` as text.
    private static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "nu", "login"]

    static func isIdleShell(_ window: TerminalWindow) -> Bool {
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
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let found = DurableFile.read(Self.url, decode: { try decoder.decode(ClaudeTabSnapshotModel.self, from: $0) })
        else { return }
        model = found.value
        if found.usedPrevious { trace("claude-open-tabs.json was missing or damaged: used the copy before it") }
    }

    private func loadLayout() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let found = DurableFile.read(Self.layoutURL, decode: { try decoder.decode(TabLayoutModel.self, from: $0) })
        else { return }
        layout = found.value
        if found.usedPrevious { trace("tab-layout.json was missing or damaged: used the copy before it") }
    }

    private func saveLayout() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try DurableFile.write(encoder.encode(layout), to: Self.layoutURL)
            layoutOnDisk = true
        } catch {
            layoutOnDisk = false
            traceOnChange("layout-write", "🔴 could not write tab-layout.json: \(error.localizedDescription)")
            Self.logger.error("could not write tab-layout.json: \(error, privacy: .public)")
        }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try DurableFile.write(encoder.encode(model), to: Self.url)
            written = model
            writtenAt = Date()
        } catch {
            written = nil
            traceOnChange("write", "🔴 could not write claude-open-tabs.json: \(error.localizedDescription)")
            Self.logger.error("could not write claude-open-tabs.json: \(error, privacy: .public)")
        }
    }
}
