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
    }

    // MARK: - Refreshing

    func refresh() {
        ClaudeTranscriptIndex.shared.refresh()
        liveIDs = ClaudeSessionRegistry.shared.runningSessionIDs()
    }

    private func apply(_ sessions: [ClaudeTranscriptSummary]) {
        liveIDs = ClaudeSessionRegistry.shared.runningSessionIDs()
        rebuild(from: sessions, query: query)
    }

    private func rebuild(from sessions: [ClaudeTranscriptSummary], query: String) {
        totalCount = sessions.count
        let matching = sessions.filter { Self.matches($0, query: query) }
        sections = Self.group(matching, now: Date(), calendar: .current)

        // Keep the selection if it survived the filter, otherwise select the newest row so Return
        // always does something.
        let visible = sections.flatMap(\.sessions).map(\.id)
        if let selectedID, visible.contains(selectedID) { return }
        selectedID = visible.first
    }

    // MARK: - Filtering and grouping

    // `nonisolated` because none of these touch the view model's state. They are pure
    // functions of their arguments, which is what lets the tests call them directly instead of
    // standing up a view model bound to his real transcript store.

    /// Matches on everything a row displays. Searching for "emote" has to find
    /// `undadasun-emote-sun-upgrade`, and searching for a phrase he remembers typing has to find
    /// the conversation he typed it in.
    nonisolated static func matches(_ session: ClaudeTranscriptSummary, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let haystack = [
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
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }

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

    // MARK: - Actions

    func resumeSelected(in target: ClaudeSessionResume.Target) {
        guard let session = selected else { return }

        // A conversation that is running somewhere else must not be resumed: a second `claude` on
        // one transcript is two processes appending to the same file.
        if liveIDs.contains(session.id), !target.isClipboard {
            NSSound.beep()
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
