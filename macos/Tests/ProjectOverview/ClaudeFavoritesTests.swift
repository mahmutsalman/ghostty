import Foundation
import Testing
@testable import Ghostty

/// ⌘⇧L opens the starred conversations: in the order he starred them, never one that is running,
/// and never one whose transcript is gone.
struct ClaudeFavoritesTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func summary(_ id: String) -> ClaudeTranscriptSummary {
        ClaudeSessionsViewModelTests.summary(id: id, title: id, at: t0)
    }

    static let sessions = ["a", "b", "c", "d"].map(summary)

    @Test func opensInTheOrderTheyWereStarred() {
        let starred = ["c": Self.t0, "a": Self.t0.addingTimeInterval(10), "b": Self.t0.addingTimeInterval(20)]
        let ids = ClaudeFavorites.toOpen(starred: starred, sessions: Self.sessions, running: []).map(\.id)
        #expect(ids == ["c", "a", "b"])
    }

    @Test func aRunningFavouriteIsNeverOpenedTwice() {
        let starred = ["a": Self.t0, "b": Self.t0.addingTimeInterval(1)]
        let ids = ClaudeFavorites.toOpen(starred: starred, sessions: Self.sessions, running: ["a"]).map(\.id)
        #expect(ids == ["b"])
    }

    @Test func aFavouriteWithNoTranscriptIsSkipped() {
        let ids = ClaudeFavorites.toOpen(starred: ["gone": Self.t0], sessions: Self.sessions, running: []).map(\.id)
        #expect(ids.isEmpty)
    }

    @Test func theFavouritesFilterShowsOnlyStarred() {
        let shown = ClaudeSessionsViewModel.visible(
            Self.sessions, query: "", filter: .favorites, colored: ["a"], favorites: ["b", "d"], now: Self.t0)
        #expect(shown.map(\.id) == ["b", "d"])
    }

    @Test func searchStillLooksThroughEverything() {
        let shown = ClaudeSessionsViewModel.visible(
            Self.sessions, query: "c", filter: .favorites, colored: [], favorites: ["b"], now: Self.t0)
        #expect(shown.map(\.id) == ["c"])
    }
}
