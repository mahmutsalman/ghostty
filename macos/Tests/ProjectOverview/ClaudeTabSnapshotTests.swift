import Foundation
import Testing
@testable import Ghostty

/// "Restore Claude Tabs" must bring back what a quit, a crash or a ⌘W took away, and nothing else.
/// The thing it must NEVER do is open a conversation that is still running somewhere.
struct ClaudeTabSnapshotTests {
    typealias Model = ClaudeTabSnapshotModel

    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func live(_ id: String, tab: String) -> Model.Live {
        .init(sessionID: id, tabKey: "tab:" + tab, cwd: "/Users/test", title: id)
    }

    /// Three tabs running claude, seen by this launch.
    static func threeOpen() -> Model {
        var model = Model()
        model.update(
            live: [live("a", tab: "1"), live("b", tab: "2"), live("c", tab: "3")],
            openTabKeys: ["tab:1", "tab:2", "tab:3"],
            seenThisLaunch: ["a", "b", "c"], now: t0)
        return model
    }

    @Test func whileEverythingRunsNothingIsOffered() {
        let model = Self.threeOpen()
        #expect(model.toRestore(running: ["a", "b", "c"], now: Self.t0).isEmpty)
    }

    @Test func afterARestartAllComeBackInTabOrder() {
        // A new launch: nothing seen yet, restored tabs exist but run no claude.
        var model = Self.threeOpen()
        model.update(live: [], openTabKeys: ["tab:1", "tab:2", "tab:3"], seenThisLaunch: [],
                     now: Self.t0.addingTimeInterval(3600))
        let ids = model.toRestore(running: [], now: Self.t0.addingTimeInterval(3600)).map(\.sessionID)
        #expect(ids == ["a", "b", "c"])
    }

    /// 2026-12-16: one click resumed six conversations whose tabs had come back EMPTY at the
    /// launch before, and that he had left that way for a whole day. Only what was running when the
    /// app last went away is his "last tabs".
    @Test func onlyWhatRanInTheLaunchThatEndedComesBack() {
        var model = Model()
        let open: Set<String> = ["tab:1", "tab:2"]
        // Launch 1: a and b both run.
        model.update(live: [Self.live("a", tab: "1"), Self.live("b", tab: "2")], openTabKeys: open,
                     seenThisLaunch: ["a", "b"], launch: 1, now: Self.t0)
        // Launch 2: both tabs come back empty; he resumes only a, and b is left offered all day.
        let day = Self.t0.addingTimeInterval(3600)
        model.update(live: [], openTabKeys: open, seenThisLaunch: [], launch: 2, now: day)
        #expect(model.toRestore(running: [], now: day).map(\.sessionID) == ["a", "b"])
        model.update(live: [Self.live("a", tab: "1")], openTabKeys: open,
                     seenThisLaunch: ["a"], launch: 2, now: day)
        // Launch 3: only a ran last time, so only a is offered.
        let next = day.addingTimeInterval(3600)
        model.update(live: [], openTabKeys: open, seenThisLaunch: [], launch: 3, now: next)
        #expect(model.toRestore(running: [], now: next).map(\.sessionID) == ["a"])
    }

    @Test func aListFromBeforeLaunchesWereCountedIsKeptForOneLaunchOnly() {
        var model = Self.threeOpen()                  // no launch numbers at all
        let later = Self.t0.addingTimeInterval(3600)
        let open: Set<String> = ["tab:1", "tab:2", "tab:3"]
        model.update(live: [], openTabKeys: open, seenThisLaunch: [], launch: 1, now: later)
        #expect(model.toRestore(running: [], now: later).map(\.sessionID) == ["a", "b", "c"])
        // 2026-12-16: kept forever, they came back after every restart. One launch, then gone.
        model.update(live: [], openTabKeys: open, seenThisLaunch: [], launch: 2, now: later)
        #expect(model.toRestore(running: [], now: later).isEmpty)
    }

    @Test func aColouredTabClosedOneLaunchAgoIsNotOfferedAfterTheNext() {
        var model = Model()
        model.update(live: [Self.live("a", tab: "1")], openTabKeys: ["tab:1"],
                     seenThisLaunch: ["a"], colored: ["a"], launch: 1, now: Self.t0)
        model.update(live: [], openTabKeys: [], seenThisLaunch: ["a"], colored: ["a"],
                     launch: 1, now: Self.t0)            // he closes it
        model.update(live: [], openTabKeys: [], seenThisLaunch: [], colored: ["a"],
                     launch: 2, now: Self.t0)
        #expect(model.toRestore(running: [], colored: ["a"], now: Self.t0).map(\.sessionID) == ["a"])
        model.update(live: [], openTabKeys: [], seenThisLaunch: [], colored: ["a"],
                     launch: 3, now: Self.t0)
        #expect(model.toRestore(running: [], colored: ["a"], now: Self.t0).isEmpty)
    }

    @Test func aTabClosedByMistakeComesBack() {
        var model = Self.threeOpen()
        let later = Self.t0.addingTimeInterval(60)
        model.update(live: [Self.live("a", tab: "1"), Self.live("c", tab: "3")],
                     openTabKeys: ["tab:1", "tab:3"], seenThisLaunch: ["a", "b", "c"], now: later)
        #expect(model.toRestore(running: ["a", "c"], now: later).map(\.sessionID) == ["b"])
    }

    @Test func aClosedTabIsForgottenAfterTheGrace() {
        var model = Self.threeOpen()
        model.update(live: [Self.live("a", tab: "1")], openTabKeys: ["tab:1"],
                     seenThisLaunch: ["a", "b", "c"], now: Self.t0)
        let late = Self.t0.addingTimeInterval(Model.closedGrace + 1)
        #expect(model.toRestore(running: ["a"], now: late).isEmpty)
    }

    @Test func exitingClaudeInAnOpenTabIsNotALoss() {
        var model = Self.threeOpen()
        model.update(live: [Self.live("a", tab: "1"), Self.live("c", tab: "3")],
                     openTabKeys: ["tab:1", "tab:2", "tab:3"], seenThisLaunch: ["a", "b", "c"], now: Self.t0)
        #expect(!model.tabs.map(\.sessionID).contains("b"))
    }

    /// 2026-12-22: a shutdown stopped four at once with their tabs still open; all four were dropped.
    @Test func severalStoppingAtOnceInOpenTabsIsAShutdownNotAnExit() {
        var model = Model()
        model.update(live: [Self.live("a", tab: "1"), Self.live("b", tab: "2"), Self.live("c", tab: "3")],
                     openTabKeys: ["tab:1", "tab:2", "tab:3"], seenThisLaunch: ["a", "b", "c"], launch: 1, now: Self.t0)
        model.update(live: [Self.live("a", tab: "1")],
                     openTabKeys: ["tab:1", "tab:2", "tab:3"], seenThisLaunch: ["a", "b", "c"], launch: 1, now: Self.t0)
        #expect(model.tabs.map(\.sessionID) == ["a", "b", "c"])
        // Next launch, nothing running yet: both are offered.
        var next = model
        next.update(live: [], openTabKeys: [], seenThisLaunch: [], launch: 2, now: Self.t0.addingTimeInterval(3600))
        #expect(next.toRestore(running: [], now: Self.t0.addingTimeInterval(3600)).map(\.sessionID) == ["a", "b", "c"])
    }

    @Test func aNewConversationInTheSameTabReplacesTheOld() {
        var model = Self.threeOpen()
        model.update(live: [Self.live("a", tab: "1"), Self.live("b2", tab: "2"), Self.live("c", tab: "3")],
                     openTabKeys: ["tab:1", "tab:2", "tab:3"], seenThisLaunch: ["a", "b", "c", "b2"], now: Self.t0)
        #expect(model.tabs.map(\.sessionID) == ["a", "b2", "c"])
    }

    @Test func aRestartNeverMarksTheOldTabsClosed() {
        // Restarted, he resumes only "a". "b" and "c" must stay restorable, not become "closed".
        var model = Self.threeOpen()
        let later = Self.t0.addingTimeInterval(Model.closedGrace * 4)
        model.update(live: [Self.live("a", tab: "1")], openTabKeys: ["tab:1", "tab:2", "tab:3"],
                     seenThisLaunch: ["a"], now: later)
        #expect(model.toRestore(running: ["a"], now: later).map(\.sessionID) == ["b", "c"])
    }

    @Test func aRunningConversationIsNeverOffered() {
        var model = Self.threeOpen()
        model.update(live: [], openTabKeys: [], seenThisLaunch: [], now: Self.t0)
        // "b" was resumed in another terminal app in the meantime.
        #expect(!model.toRestore(running: ["b"], now: Self.t0).map(\.sessionID).contains("b"))
    }

    @Test func unrestoredOldTabsExpireAfterAWeek() {
        var model = Self.threeOpen()
        model.update(live: [], openTabKeys: [], seenThisLaunch: [],
                     now: Self.t0.addingTimeInterval(Model.maxAge + 1))
        #expect(model.tabs.isEmpty)
    }

    @Test func survivesADiskRoundTrip() throws {
        let model = Self.threeOpen()
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(Model.self, from: encoder.encode(model))
        #expect(back == model)
    }

    // MARK: - First launch after the build that had no list

    static func recorded(_ id: String, tab: String, at offset: TimeInterval) -> Model.Recorded {
        .init(tabKey: "tab:" + tab, sessionID: id, cwd: "/Users/test", title: id,
              recordedAt: t0.addingTimeInterval(offset))
    }

    @Test func theRestoredTabsSeedTheList() {
        let model = Model.seed(
            restored: [Self.recorded("a", tab: "1", at: 0), Self.recorded("b", tab: "2", at: 0)],
            knownToHook: ["a", "b"], now: Self.t0)
        #expect(model.toRestore(running: [], now: Self.t0).map(\.sessionID) == ["a", "b"])
        #expect(model.tabs.map(\.tabKey) == ["tab:1", "tab:2"])
    }

    @Test func twoTabsClaimingOneConversationGiveItToTheNewest() {
        // Measured 2026-12-12: projects.json had the Jobhunt conversation on 17 tab keys.
        let model = Model.seed(
            restored: [Self.recorded("job", tab: "old", at: 0), Self.recorded("job", tab: "new", at: 60)],
            knownToHook: ["job"], now: Self.t0)
        #expect(model.tabs.map(\.tabKey) == ["tab:new"])
    }

    @Test func aConversationTheHookNeverSawIsNotSeeded() {
        let model = Model.seed(
            restored: [Self.recorded("a", tab: "1", at: 0), Self.recorded("ghost", tab: "2", at: 0)],
            knownToHook: ["a"], now: Self.t0)
        #expect(model.tabs.map(\.sessionID) == ["a"])
    }

    @Test func aSeededTabIsNotDroppedBeforeHeRestoresIt() {
        var model = Model.seed(restored: [Self.recorded("a", tab: "1", at: 0)], knownToHook: ["a"], now: Self.t0)
        model.update(live: [], openTabKeys: ["tab:1"], seenThisLaunch: [], now: Self.t0.addingTimeInterval(5))
        #expect(model.toRestore(running: [], now: Self.t0).map(\.sessionID) == ["a"])
    }

    // MARK: - Coloured tabs are his working set (2026-12-12)

    /// Close tab "b" at t0, then look again `later` seconds on.
    static func closedB(coloured: Set<String>, later: TimeInterval) -> (Model, Date) {
        var model = threeOpen()
        model.update(live: [live("a", tab: "1"), live("c", tab: "3")], openTabKeys: ["tab:1", "tab:3"],
                     seenThisLaunch: ["a", "b", "c"], colored: coloured, now: t0)
        let then = t0.addingTimeInterval(later)
        model.update(live: [live("a", tab: "1"), live("c", tab: "3")], openTabKeys: ["tab:1", "tab:3"],
                     seenThisLaunch: ["a", "b", "c"], colored: coloured, now: then)
        return (model, then)
    }

    @Test func aColouredTabClosedHoursAgoIsStillOffered() {
        let (model, then) = Self.closedB(coloured: ["b"], later: 2 * 3600)
        #expect(model.toRestore(running: ["a", "c"], colored: ["b"], now: then).map(\.sessionID) == ["b"])
    }

    @Test func anUncolouredTabClosedPastTheGraceIsNot() {
        let (model, then) = Self.closedB(coloured: [], later: Model.closedGrace + 60)
        #expect(model.toRestore(running: ["a", "c"], colored: [], now: then).isEmpty)
    }

    @Test func aColouredTabIsStillForgottenAfterAWeek() {
        let (model, then) = Self.closedB(coloured: ["b"], later: Model.maxAge + 60)
        #expect(model.toRestore(running: ["a", "c"], colored: ["b"], now: then).isEmpty)
    }

    @Test func aColouredConversationEndedWithItsTabOpenIsStillDropped() {
        var model = Self.threeOpen()
        model.update(live: [Self.live("a", tab: "1"), Self.live("c", tab: "3")],
                     openTabKeys: ["tab:1", "tab:2", "tab:3"], seenThisLaunch: ["a", "b", "c"],
                     colored: ["b"], now: Self.t0)
        #expect(!model.tabs.map(\.sessionID).contains("b"))
    }
}
