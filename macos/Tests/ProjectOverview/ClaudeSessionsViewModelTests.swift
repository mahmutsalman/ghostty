import Foundation
import Testing
@testable import Ghostty

/// The window's own logic: how conversations are grouped into days, what search matches, and how
/// the selection moves. All of it is pure, and all of it is fed a fixed `now` and `Calendar` —
/// anything reading the clock itself would pass all afternoon and fail at midnight.
struct ClaudeSessionsViewModelTests {

    /// Istanbul, because that is where he is and because a UTC-only test would not catch a
    /// timezone bug — transcripts record UTC and rows must read in local time.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }

    static func summary(
        id: String = UUID().uuidString,
        title: String = "a conversation",
        prompt: String? = nil,
        reply: String? = nil,
        directory: String? = "/Users/test",
        branch: String? = nil,
        at lastActivity: Date
    ) -> ClaudeTranscriptSummary {
        ClaudeTranscriptSummary(
            id: id,
            title: title,
            lastPrompt: prompt,
            lastAssistantText: reply,
            resumeDirectory: directory,
            gitBranch: branch,
            firstActivity: lastActivity,
            lastActivity: lastActivity,
            byteSize: 4_096,
            costUSD: nil)
    }

    // MARK: - Day grouping

    @Test func sectionsAreLabelledTodayYesterdayWeekdayThenDate() throws {
        let calendar = Self.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 21))!

        func title(daysAgo: Int, hour: Int = 12) -> String {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            let at = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            return ClaudeSessionsViewModel.sectionTitle(for: at, now: now, calendar: calendar)
        }

        #expect(title(daysAgo: 0) == "Today")
        #expect(title(daysAgo: 1) == "Yesterday")
        #expect(title(daysAgo: 3) == "Friday")          // 2026-09-04
        #expect(title(daysAgo: 20) == "18 August")      // past a week, a date is more use
        #expect(title(daysAgo: 400) == "3 August 2025") // a different year says so
    }

    @Test func conversationsAreBucketedByLocalDayNewestFirst() throws {
        let calendar = Self.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 21))!
        let today = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now)!
        let earlierToday = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now)!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!

        let sections = ClaudeSessionsViewModel.group(
            [
                Self.summary(title: "newest", at: today),
                Self.summary(title: "also today", at: earlierToday),
                Self.summary(title: "the day before", at: yesterday),
            ],
            now: now,
            calendar: calendar)

        #expect(sections.map(\.title) == ["Today", "Yesterday"])
        #expect(sections[0].sessions.map(\.title) == ["newest", "also today"])
        #expect(sections[1].sessions.map(\.title) == ["the day before"])
    }

    /// 🔴 A conversation at 00:30 Istanbul is 21:30 the *previous* day in UTC. Grouping on the raw
    /// UTC day would file half his late-night sessions under the wrong heading.
    @Test func aLateNightConversationIsGroupedByHisLocalDay() throws {
        let calendar = Self.calendar
        let utc = Calendar(identifier: .gregorian)

        // 2026-09-06T21:30Z — which is 2026-09-07 00:30 in Istanbul.
        let instant = Date(timeIntervalSince1970: 1_788_730_200)
        #expect(ClaudeSessionsViewModel.dayKey(for: instant, calendar: calendar) == "2026-09-07")
        var utcCalendar = utc
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
        #expect(ClaudeSessionsViewModel.dayKey(for: instant, calendar: utcCalendar) == "2026-09-06")
    }

    // MARK: - Search

    @Test func searchLooksAtEverythingARowShows() throws {
        let session = Self.summary(
            title: "undadasun-emote-sun-upgrade",
            prompt: "you can deactivate hopesiren",
            reply: "Swap complete, and verified against Twitch's API",
            directory: "/Users/mahmutsalman/Documents/MyCodingProjects/Projects/ProjectTwitch",
            branch: "custom/features",
            at: Date())

        for needle in ["emote", "EMOTE", "hopesiren", "Twitch's API", "ProjectTwitch", "custom/features"] {
            #expect(ClaudeSessionsViewModel.matches(session, query: needle), "should match \(needle)")
        }
        #expect(ClaudeSessionsViewModel.matches(session, query: "kinesinreef") == false)
        // An empty or whitespace query is not a filter.
        #expect(ClaudeSessionsViewModel.matches(session, query: ""))
        #expect(ClaudeSessionsViewModel.matches(session, query: "   "))
    }

    /// His own name (right-click → Rename…, 2026-12-16) is searched too, and only for that session.
    @Test func searchFindsHisOwnName() throws {
        let session = Self.summary(title: "vertical-tabs-sidebar", prompt: "restart", reply: "done",
                                   directory: "/tmp", branch: "main", at: Date())
        #expect(ClaudeSessionsViewModel.matches(session, query: "pentablet") == false)
        #expect(ClaudeSessionsViewModel.matches(session, query: "pentablet", name: "Pentablet drawing app"))
        let shown = ClaudeSessionsViewModel.visible([session], query: "pentablet", filter: .all, colored: [],
                                                    names: [session.id: "Pentablet drawing app"], now: Date())
        #expect(shown.map(\.id) == [session.id])
        #expect(ClaudeSessionNames.clean("  two\nlines  ") == "two lines")
    }

    // MARK: - Selection

    /// 🔴 The rows are drawn in per-day sections but navigate as one list: ↓ on the last row of
    /// Today must land on the first row of Yesterday.
    @Test func theSelectionCrossesSectionBoundariesAndClampsAtTheEnds() throws {
        let rows = ["today-1", "today-2", "yesterday-1", "yesterday-2"]

        #expect(ClaudeSessionsViewModel.selection(after: "today-2", in: rows, by: 1) == "yesterday-1")
        #expect(ClaudeSessionsViewModel.selection(after: "yesterday-1", in: rows, by: -1) == "today-2")

        // Clamped, not wrapped: coming back round to the top loses your place in a long list.
        #expect(ClaudeSessionsViewModel.selection(after: "today-1", in: rows, by: -1) == "today-1")
        #expect(ClaudeSessionsViewModel.selection(after: "yesterday-2", in: rows, by: 1) == "yesterday-2")

        // A selection the filter has removed falls back to the top row rather than to nothing.
        #expect(ClaudeSessionsViewModel.selection(after: "filtered-out", in: rows, by: 1) == "today-1")
        #expect(ClaudeSessionsViewModel.selection(after: nil, in: rows, by: 1) == "today-1")
        #expect(ClaudeSessionsViewModel.selection(after: "today-1", in: [], by: 1) == nil)
    }

    // MARK: - Row text

    @Test func relativeTimeReadsInWholeUnits() throws {
        let now = Date()
        func ago(_ seconds: TimeInterval) -> String {
            ClaudeSessionsViewModel.relativeTime(from: now.addingTimeInterval(-seconds), to: now)
        }
        #expect(ago(5) == "just now")
        #expect(ago(18 * 60) == "18 min ago")
        #expect(ago(5 * 3_600) == "5h ago")
        #expect(ago(3 * 86_400) == "3d ago")
        #expect(ago(20 * 86_400) == "2w ago")
    }

    @Test func aMultiLinePromptIsFlattenedToOneLine() throws {
        let text = "  i should understand\n\nthe core logic\tbefore code   "
        #expect(ClaudeSessionRow.oneLine(text) == "i should understand the core logic before code")

        let long = String(repeating: "word ", count: 100)
        #expect(ClaudeSessionRow.oneLine(long).count == 160)
        #expect(ClaudeSessionRow.oneLine(long).hasSuffix("\u{2026}"))
    }

    // MARK: - The command

    /// 🔴 The session id is read out of a filename on disk, so the UUID check is the only thing
    /// standing between that value and a shell command line.
    @Test func onlyAUUIDBecomesACommand() throws {
        let id = "39d50c75-97c0-4d41-9af4-12ec2a497d49"
        #expect(ClaudeSessionResume.command(forSessionID: id) == "claude --resume \(id)")

        for hostile in ["; rm -rf ~", "$(whoami)", "`id`", "39d50c75 && echo", "", "not-a-uuid"] {
            #expect(ClaudeSessionResume.command(forSessionID: hostile) == nil, "refused: \(hostile)")
        }
    }

    // MARK: - Open ticked rows in a new window

    @Test func openingTickedRowsSkipsLiveOnesAndKeepsListOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let newest = Self.summary(title: "newest", at: now)
        let live = Self.summary(title: "running elsewhere", at: now.addingTimeInterval(-60))
        let unticked = Self.summary(title: "not ticked", at: now.addingTimeInterval(-120))
        let oldest = Self.summary(title: "oldest", at: now.addingTimeInterval(-180))

        let opened = ClaudeSessionsViewModel.sessionsToOpen(
            checked: [oldest.id, live.id, newest.id],
            from: [newest, live, unticked, oldest],
            live: [live.id])

        #expect(opened.map(\.title) == ["newest", "oldest"])
    }

    // MARK: - Session colours

    /// The colour store saves a hex and reads it back through `closest(toHex:)`. If any palette
    /// colour came back as a different one, a session would silently change colour on reload.
    @Test func everyPaletteColourSurvivesTheHexRoundTrip() {
        for color in TerminalTabColor.allCases where color != .none {
            #expect(TerminalTabColor.closest(toHex: color.hex!) == color, "\(color)")
        }
    }

    // MARK: - Mine / Coloured / All

    /// now, 2 days old, 4 days old + coloured, 4 days old plain, 60 days old plain.
    static func filterRows(now: Date) -> [ClaudeTranscriptSummary] {
        let day: TimeInterval = 86_400
        return [
            summary(id: "fresh", title: "fresh", at: now.addingTimeInterval(-600)),
            summary(id: "two-days", title: "two days", at: now.addingTimeInterval(-2 * day)),
            summary(id: "old-coloured", title: "jobhunt", at: now.addingTimeInterval(-4 * day)),
            summary(id: "old-plain", title: "old plain", at: now.addingTimeInterval(-4 * day)),
            summary(id: "ancient", title: "ancient archive", at: now.addingTimeInterval(-60 * day)),
        ]
    }

    static func shown(
        _ filter: ClaudeSessionsViewModel.Filter, query: String = "", now: Date
    ) -> [String] {
        ClaudeSessionsViewModel.visible(
            filterRows(now: now), query: query, filter: filter,
            colored: ["old-coloured"], now: now).map(\.id)
    }

    @Test func mineIsColouredOrRecentAndNothingElse() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Self.shown(.mine, now: now) == ["fresh", "two-days", "old-coloured"])
    }

    @Test func colouredShowsOnlyColouredAndAllShowsEverything() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Self.shown(.colored, now: now) == ["old-coloured"])
        #expect(Self.shown(.all, now: now).count == 5)
    }

    /// The edge of "recent": exactly three days is in, one second past is out.
    @Test func recentEndsAtThreeDays() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = ClaudeSessionsViewModel.recentWindow
        let edge = Self.summary(id: "edge", at: now.addingTimeInterval(-window))
        let past = Self.summary(id: "past", at: now.addingTimeInterval(-window - 1))
        let shown = ClaudeSessionsViewModel.visible(
            [edge, past], query: "", filter: .mine, colored: [], now: now).map(\.id)
        #expect(shown == ["edge"])
    }

    /// Typing a word must find a conversation the filter is hiding — otherwise it looks deleted.
    @Test func searchLooksThroughEverythingWhateverTheFilter() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for filter in ClaudeSessionsViewModel.Filter.allCases {
            #expect(Self.shown(filter, query: "ancient", now: now) == ["ancient"], "\(filter)")
        }
    }

    @Test func nothingTickedOpensNothing() {
        let row = Self.summary(at: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(ClaudeSessionsViewModel.sessionsToOpen(checked: [], from: [row], live: []).isEmpty)
    }
}
