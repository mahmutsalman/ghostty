import Combine
import Foundation
import SwiftUI

/// Custom fork (Slice 8): the state behind the Claude Sessions window — the search query, the
/// day grouping, and which row is selected.
@MainActor
final class ClaudeSessionsViewModel: ObservableObject {
    /// One day's worth of conversations.
    struct Section: Identifiable, Equatable {
        let id: String        // the day, as `yyyy-MM-dd`, so it is stable across refreshes
        let title: String     // "Today", "Yesterday", "Friday", "22 August"
        let sessions: [ClaudeTranscriptSummary]
    }

    @Published var query: String = ""
    @Published private(set) var sections: [Section] = []
    @Published var selectedID: String?

    /// The conversations running right now. Read from the registry rather than stored on a summary:
    /// it is not a property of a file, it changes while the window is open, and caching it with the
    /// rest of a summary would freeze it.
    @Published private(set) var liveIDs: Set<String> = []

    /// Where each running conversation is, for the row's "in Terminal · ttys000" and for Return.
    @Published private(set) var liveLocations: [String: ClaudeSessionRegistry.Location] = [:]

    /// A one-line message under the header, e.g. why Return did not open a LIVE row.
    @Published var notice: String?

    /// Which conversations the list shows when nothing is typed in the search field.
    enum Filter: String, CaseIterable, Identifiable {
        /// Coloured, or used in the last few days — the ones he actually goes back to.
        case mine
        case colored
        /// Starred. The set ⌘⇧L opens in one click.
        case favorites
        case all

        var id: String { rawValue }
        var title: String {
            switch self {
            case .mine: return "Mine"
            case .colored: return "Coloured"
            case .favorites: return "★ Favourites"
            case .all: return "All"
            }
        }
    }

    static let filterDefaultsKey = "ClaudeSessionsFilter"
    /// "My last sessions": touched within this long.
    static let recentWindow: TimeInterval = 3 * 86_400

    /// Saved, so the list opens the way he left it — including after an app restart.
    @Published var filter: Filter =
        Filter(rawValue: UserDefaults.standard.string(forKey: ClaudeSessionsViewModel.filterDefaultsKey) ?? "")
        ?? .mine

    /// session id -> the tab colour it last ran under. Mirrored from the store so a recolour while
    /// the window is open repaints the row.
    @Published private(set) var colors: [String: TerminalTabColor] = [:]

    /// Starred conversations. Mirrored from `ClaudeFavorites` so a star repaints the row at once.
    @Published private(set) var favorites: Set<String> = ClaudeFavorites.shared.ids

    /// His own names (right-click → Rename…). Mirrored so a rename repaints the row and search finds it.
    @Published private(set) var names: [String: String] = ClaudeSessionNames.shared.names

    private(set) var totalCount = 0
    private var cancellables: Set<AnyCancellable> = []

    init() {
        ClaudeTranscriptIndex.shared.$sessions
            .sink { [weak self] sessions in self?.apply(sessions) }
            .store(in: &cancellables)

        $query
            .sink { [weak self] query in
                guard let self else { return }
                self.rebuild(from: ClaudeTranscriptIndex.shared.sessions, query: query)
            }
            .store(in: &cancellables)

        ClaudeSessionColorStore.shared.$entries
            .sink { [weak self] entries in
                guard let self else { return }
                self.colors = entries.compactMapValues { entry in
                    let color = TerminalTabColor.closest(toHex: entry.hex)
                    return color == .none ? nil : color
                }
                if self.filter != .all { self.rebuild(from: ClaudeTranscriptIndex.shared.sessions, query: self.query) }
            }
            .store(in: &cancellables)

        ClaudeSessionNames.shared.$names
            .sink { [weak self] names in
                guard let self else { return }
                self.names = names
                if !self.query.isEmpty { self.rebuild(from: ClaudeTranscriptIndex.shared.sessions, query: self.query) }
            }
            .store(in: &cancellables)

        ClaudeFavorites.shared.$starred
            .sink { [weak self] starred in
                guard let self else { return }
                self.favorites = Set(starred.keys)
                if self.filter == .favorites {
                    self.rebuild(from: ClaudeTranscriptIndex.shared.sessions, query: self.query)
                }
            }
            .store(in: &cancellables)

        // `dropFirst`: the initial value is applied by the sinks above.
        $filter
            .dropFirst()
            .sink { [weak self] filter in
                guard let self else { return }
                UserDefaults.standard.set(filter.rawValue, forKey: Self.filterDefaultsKey)
                self.rebuild(from: ClaudeTranscriptIndex.shared.sessions, query: self.query, filter: filter)
            }
            .store(in: &cancellables)

        // A notice is about the row it was raised on; moving away from that row retires it.
        $selectedID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in self?.notice = nil }
            .store(in: &cancellables)
    }

    // MARK: - Refreshing

    func refresh() {
        ClaudeTranscriptIndex.shared.refresh()
        refreshLive()
    }

    private func refreshLive() {
        liveLocations = ClaudeSessionRegistry.shared.runningLocations()
        liveIDs = Set(liveLocations.keys)
    }

    private func apply(_ sessions: [ClaudeTranscriptSummary]) {
        refreshLive()
        rebuild(from: sessions, query: query)
    }

    /// `filter` is a parameter because `@Published` sinks fire BEFORE the property changes;
    /// reading `self.filter` inside that sink would see the old value.
    private func rebuild(
        from sessions: [ClaudeTranscriptSummary],
        query: String,
        filter: Filter? = nil
    ) {
        totalCount = sessions.count
        // `colors`, not the store: the store's own sink runs before its value lands.
        let matching = Self.visible(
            sessions, query: query, filter: filter ?? self.filter,
            colored: Set(colors.keys), favorites: favorites, names: names, now: Date())
        sections = Self.group(matching, now: Date(), calendar: .current)

        // Keep the selection if it survived the filter, otherwise select the newest row so Return
        // always does something.
        let visible = sections.flatMap(\.sessions).map(\.id)
        if let selectedID, visible.contains(selectedID) { return }
        selectedID = visible.first
    }

    // MARK: - Filtering and grouping

    /// The rows to show.
    ///
    /// 🔴 A search looks through EVERYTHING, whatever the filter says. The filter answers "what do
    /// I usually want"; typing a word answers "find this one", and finding nothing because a
    /// filter was on reads as "that conversation is gone".
    nonisolated static func visible(
        _ sessions: [ClaudeTranscriptSummary],
        query: String,
        filter: Filter,
        colored: Set<String>,
        favorites: Set<String> = [],
        names: [String: String] = [:],
        now: Date
    ) -> [ClaudeTranscriptSummary] {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searching { return sessions.filter { matches($0, query: query, name: names[$0.id]) } }

        switch filter {
        case .all:
            return sessions
        case .colored:
            return sessions.filter { colored.contains($0.id) }
        case .favorites:
            return sessions.filter { favorites.contains($0.id) }
        case .mine:
            let cutoff = now.addingTimeInterval(-recentWindow)
            return sessions.filter { colored.contains($0.id) || $0.lastActivity >= cutoff }
        }
    }

    // `nonisolated` because none of these touch the view model's state. They are pure
    // functions of their arguments, which is what lets the tests call them directly instead of
    // standing up a view model bound to his real transcript store.

    /// Matches on everything a row displays. Searching for "emote" has to find
    /// `undadasun-emote-sun-upgrade`, and searching for a phrase he remembers typing has to find
    /// the conversation he typed it in.
    nonisolated static func matches(_ session: ClaudeTranscriptSummary, query: String, name: String? = nil) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let haystack = [
            name ?? "",
            session.title,
            session.lastPrompt ?? "",
            session.lastAssistantText ?? "",
            session.resumeDirectory ?? "",
            session.gitBranch ?? "",
            session.id,
        ]
        return haystack.contains { $0.range(of: needle, options: .caseInsensitive) != nil }
    }

    /// Group by the day of last activity, newest first.
    ///
    /// 🔴 `now` and `calendar` are parameters, not `Date()` and `.current`. A test that reads the
    /// clock itself passes all afternoon and fails at midnight.
    nonisolated static func group(
        _ sessions: [ClaudeTranscriptSummary],
        now: Date,
        calendar: Calendar
    ) -> [Section] {
        var order: [String] = []
        var buckets: [String: [ClaudeTranscriptSummary]] = [:]

        for session in sessions {
            let key = dayKey(for: session.lastActivity, calendar: calendar)
            if buckets[key] == nil {
                buckets[key] = []
                order.append(key)          // `sessions` arrives newest-first, so this is the order
            }
            buckets[key]?.append(session)
        }

        return order.map { key in
            let day = buckets[key]?.first?.lastActivity ?? now
            return Section(
                id: key,
                title: sectionTitle(for: day, now: now, calendar: calendar),
                sessions: buckets[key] ?? [])
        }
    }

    nonisolated static func dayKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    nonisolated static func sectionTitle(for date: Date, now: Date, calendar: Calendar) -> String {
        // 🔴 Against `now`, never `isDateInToday` — that one reads the real clock, so the tests
        // pinned to 2026-09-07 passed that month and failed every day after.
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        // Inside the last week a weekday name is the fastest thing to recognise; past that it stops
        // being unambiguous and the date is more use.
        let daysAgo = calendar.dateComponents([.day], from: date, to: now).day ?? 0
        if daysAgo < 7 {
            formatter.dateFormat = "EEEE"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            formatter.dateFormat = "d MMMM"
        } else {
            formatter.dateFormat = "d MMMM yyyy"
        }
        return formatter.string(from: date)
    }

    /// "just now", "18 min ago", "5h ago", "3d ago". Hand-rolled rather than
    /// `RelativeDateTimeFormatter` so it is cheap enough to call per row and testable without a
    /// locale.
    nonisolated static func relativeTime(from date: Date, to now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3_600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3_600)h ago"
        case ..<604_800: return "\(seconds / 86_400)d ago"
        default: return "\(seconds / 604_800)w ago"
        }
    }

    // MARK: - Selection

    var visibleSessions: [ClaudeTranscriptSummary] { sections.flatMap(\.sessions) }

    var selected: ClaudeTranscriptSummary? {
        guard let selectedID else { return nil }
        return visibleSessions.first { $0.id == selectedID }
    }

    /// Move the selection, crossing section boundaries — the list reads as one list even though it
    /// is drawn as several.
    func moveSelection(by offset: Int) {
        selectedID = Self.selection(after: selectedID, in: visibleSessions.map(\.id), by: offset)
    }

    /// 🔴 Pure, and operating on the flattened row order, which is the whole point: the rows are
    /// drawn in per-day sections, and a ↓ on the last row of one day has to land on the first row
    /// of the next. Clamped rather than wrapped — arriving back at the top from the bottom loses
    /// your place in a list this long.
    nonisolated static func selection(after current: String?, in rows: [String], by offset: Int) -> String? {
        guard !rows.isEmpty else { return nil }
        guard let current, let index = rows.firstIndex(of: current) else { return rows.first }
        return rows[min(max(index + offset, 0), rows.count - 1)]
    }

    // MARK: - Checked rows (open many at once)

    /// Rows ticked for "Open in new window". Separate from `selectedID`, which is the keyboard
    /// cursor. Survives a search on purpose: search "kinesin", tick three, search "obs", tick two.
    @Published var checkedIDs: Set<String> = []

    func toggleChecked(_ id: String) {
        if checkedIDs.contains(id) {
            checkedIDs.remove(id)
        } else {
            checkedIDs.insert(id)
        }
    }

    /// What the button would open: ticked, not running somewhere else, in list order.
    var checkedToOpen: [ClaudeTranscriptSummary] {
        Self.sessionsToOpen(
            checked: checkedIDs, from: ClaudeTranscriptIndex.shared.sessions, live: liveIDs)
    }

    /// 🔴 Live sessions are dropped, never opened: a second `claude` on one transcript is two
    /// processes appending to the same file. Same rule as `resumeSelected`.
    ///
    /// Pure, so the tests can feed it rows without his real transcript store.
    nonisolated static func sessionsToOpen(
        checked: Set<String>,
        from sessions: [ClaudeTranscriptSummary],
        live: Set<String>
    ) -> [ClaudeTranscriptSummary] {
        sessions.filter { checked.contains($0.id) && !live.contains($0.id) }
    }

    func openCheckedInNewWindow() {
        let sessions = checkedToOpen
        guard !sessions.isEmpty else {
            NSSound.beep()
            return
        }
        if ClaudeSessionResume.resumeInNewWindow(sessions) > 0 {
            checkedIDs = []
            ClaudeSessionsController.shared.hide()
        }
    }

    // MARK: - Favourites

    func toggleFavorite(_ id: String? = nil) {
        guard let id = id ?? selectedID else { return }
        ClaudeFavorites.shared.toggle(id)
    }

    /// How many ⌘⇧L would open right now (starred, on disk, not running).
    var favoritesToOpenCount: Int {
        ClaudeFavorites.toOpen(
            starred: ClaudeFavorites.shared.starred,
            sessions: ClaudeTranscriptIndex.shared.sessions,
            running: liveIDs).count
    }

    func openFavorites() {
        if ClaudeFavorites.shared.openAll() > 0 {
            ClaudeSessionsController.shared.hide()
        }
    }

    // MARK: - Actions

    func resumeSelected(in target: ClaudeSessionResume.Target) {
        guard let session = selected else { return }

        // A conversation that is running somewhere else must not be resumed: a second `claude` on
        // one transcript is two processes appending to the same file.
        //
        // It used to just beep, which left him with a row that did nothing and no reason why.
        // Now it goes to where the conversation is, as far as that can be done from here.
        if liveIDs.contains(session.id), !target.isClipboard {
            guard let location = liveLocations[session.id] else {
                NSSound.beep()
                return
            }
            if ClaudeSessionRegistry.shared.reveal(location) {
                ClaudeSessionsController.shared.hide()
            } else {
                notice = "Already running in \(location.label). Close it there to open it here."
            }
            return
        }

        if ClaudeSessionResume.resume(session, in: target), !target.isClipboard {
            ClaudeSessionsController.shared.hide()
        }
    }
}

extension ClaudeSessionResume.Target {
    var isClipboard: Bool {
        if case .clipboard = self { return true }
        return false
    }
}
