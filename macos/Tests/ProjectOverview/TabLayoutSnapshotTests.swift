import Foundation
import Testing
@testable import Ghostty

/// "Bring My Last Tabs" must rebuild every window as its own window, with its own tabs in their
/// old order — never pile three windows into one.
struct TabLayoutSnapshotTests {
    typealias Layout = TabLayoutModel

    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A tab in window `w` (named after its first tab, as the app does).
    static func tab(_ key: String, window w: String, order: Int, color: Int? = nil) -> Layout.Tab {
        .init(tabKey: key, windowID: w, windowFrame: "{{0, 0}, {800, 600}}", order: order,
              cwd: "/Users/test/\(key)", title: key, color: color, lastSeenOpen: t0)
    }

    /// Window A = a1 a2 a3, window B = b1 b2, window C = c1 c2 c3 c4, all seen by this launch.
    static func threeWindows() -> Layout {
        var layout = Layout()
        let live = [
            tab("a1", window: "a1", order: 0), tab("a2", window: "a1", order: 1, color: 4),
            tab("a3", window: "a1", order: 2),
            tab("b1", window: "b1", order: 3), tab("b2", window: "b1", order: 4),
            tab("c1", window: "c1", order: 5), tab("c2", window: "c1", order: 6),
            tab("c3", window: "c1", order: 7), tab("c4", window: "c1", order: 8),
        ]
        layout.update(live: live, seenThisLaunch: Set(live.map(\.tabKey)), now: t0)
        return layout
    }

    static func claude(_ id: String, tab: String, window: String?, order: Int) -> ClaudeTabSnapshotModel.Tab {
        .init(sessionID: id, tabKey: tab, cwd: "/Users/test", title: id, order: order,
              lastSeenOpen: t0, closedAt: nil, windowID: window, windowFrame: nil)
    }

    /// A tab that did not come back at the last launch, and that he did not bring back then
    /// either, is not offered a second time.
    @Test func aTabLeftBehindForAWholeLaunchIsNotOfferedAgain() {
        var layout = Layout()
        let live = [Self.tab("a1", window: "a1", order: 0), Self.tab("a2", window: "a1", order: 1)]
        layout.update(live: live, seenThisLaunch: ["a1", "a2"], launch: 1, now: Self.t0)
        // Launch 2: only a1 comes back; a2 is offered.
        layout.update(live: [live[0]], seenThisLaunch: ["a1"], launch: 2, now: Self.t0)
        #expect(layout.tabs.map(\.tabKey) == ["a1", "a2"])
        // Launch 3: a2 was never brought back during launch 2, so it is gone.
        layout.update(live: [live[0]], seenThisLaunch: ["a1"], launch: 3, now: Self.t0)
        #expect(layout.tabs.map(\.tabKey) == ["a1"])
    }

    /// 2026-12-16: he closed a whole window; one click rebuilt it as a new window.
    @Test func aClosedTabNeverRebuildsAWindowOfItsOwn() {
        var layout = Self.threeWindows()
        layout.update(live: [], seenThisLaunch: [], now: Self.t0)
        var closed = Self.claude("s1", tab: "c2", window: "c1", order: 0)
        closed.closedAt = Self.t0
        let plan = TabRestorePlan.make(claude: [closed], layout: [], openTabKeys: [])
        #expect(plan.map(\.windowID) == [""])          // "" = the window in front
    }

    @Test func aPowerCutBringsBackThreeWindowsNotOne() {
        // New launch, nothing restored natively: every remembered tab is waiting.
        var layout = Self.threeWindows()
        layout.update(live: [], seenThisLaunch: [], now: Self.t0.addingTimeInterval(3600))
        let plan = TabRestorePlan.make(claude: [], layout: layout.tabs, openTabKeys: [])

        #expect(plan.map(\.windowID) == ["a1", "b1", "c1"])
        #expect(plan.map { $0.items.map(\.tabKey) } == [["a1", "a2", "a3"], ["b1", "b2"], ["c1", "c2", "c3", "c4"]])
        #expect(plan[0].items[1].color == 4)
        #expect(plan[0].items[0].cwd == "/Users/test/a1")
    }

    @Test func aFreshDefaultWindowDoesNotEraseTheRemembered() {
        // After the power cut Ghostty opens one new empty window before he clicks anything.
        var layout = Self.threeWindows()
        let fresh = Self.tab("x1", window: "x1", order: 0)
        layout.update(live: [fresh], seenThisLaunch: ["x1"], now: Self.t0.addingTimeInterval(3600))
        let plan = TabRestorePlan.make(claude: [], layout: layout.tabs, openTabKeys: ["x1"])
        #expect(plan.map(\.windowID) == ["a1", "b1", "c1"])
        #expect(plan.reduce(0) { $0 + $1.items.count } == 9)
    }

    @Test func conversationsGoIntoTheirOwnWindowAmongTheShells() {
        var layout = Self.threeWindows()
        layout.update(live: [], seenThisLaunch: [], now: Self.t0)
        let plan = TabRestorePlan.make(
            claude: [Self.claude("s-b2", tab: "b2", window: "b1", order: 0)],
            layout: layout.tabs, openTabKeys: [])
        let b = plan.first { $0.windowID == "b1" }
        #expect(b?.items.map(\.tabKey) == ["b1", "b2"])
        #expect(b?.items.map(\.sessionID) == [nil, "s-b2"])
        // Not duplicated as a plain shell anywhere else.
        #expect(plan.flatMap(\.items).filter { $0.tabKey == "b2" }.count == 1)
    }

    @Test func nativeRestoreMeansOnlyTheConversationIsMissing() {
        // Ghostty restored every tab itself; only `claude` is gone from b2.
        let layout = Self.threeWindows()
        let all = Set(layout.tabs.map(\.tabKey))
        let plan = TabRestorePlan.make(
            claude: [Self.claude("s-b2", tab: "b2", window: "b1", order: 0)],
            layout: layout.tabs, openTabKeys: all)
        #expect(plan.count == 1)
        #expect(plan[0].items.map(\.sessionID) == ["s-b2"])
    }

    @Test func aTabHeClosedThisLaunchIsNotBroughtBack() {
        var layout = Self.threeWindows()
        let remaining = layout.tabs.filter { $0.tabKey != "c3" }
        layout.update(live: remaining, seenThisLaunch: Set(layout.tabs.map(\.tabKey)), now: Self.t0)
        #expect(!layout.tabs.map(\.tabKey).contains("c3"))
    }

    @Test func whenAWindowsFirstTabCloses_itsMissingTabsFollowTheNewName() {
        // Previous launch: window A = a1 a2 a3. This launch only a2 and a3 came back, and the
        // window is now named after a2. a1 must still go to THAT window, not a new one.
        var layout = Self.threeWindows()
        let back = [Self.tab("a2", window: "a2", order: 0), Self.tab("a3", window: "a2", order: 1)]
        layout.update(live: back, seenThisLaunch: ["a2", "a3"], now: Self.t0)
        let a1 = layout.tabs.first { $0.tabKey == "a1" }
        #expect(a1?.windowID == "a2")
    }

    @Test func restoredTabsAreForgottenSoASecondClickOpensNothing() {
        var layout = Self.threeWindows()
        layout.update(live: [], seenThisLaunch: [], now: Self.t0)
        layout.forget(Set(layout.tabs.map(\.tabKey)))
        #expect(TabRestorePlan.make(claude: [], layout: layout.tabs, openTabKeys: []).isEmpty)
    }

    @Test func orderIsStableBetweenRefreshes() {
        var layout = Self.threeWindows()
        layout.update(live: [], seenThisLaunch: [], now: Self.t0)
        let first = layout.tabs.map(\.order)
        layout.update(live: [], seenThisLaunch: [], now: Self.t0)
        #expect(layout.tabs.map(\.order) == first)
    }

    @Test func aListFromBeforeWindowsWereRecordedStillDecodes() throws {
        let json = """
        {"tabs":[{"sessionID":"s1","tabKey":"tab:1","order":0,"lastSeenOpen":"2026-12-12T10:00:00Z"}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let model = try decoder.decode(ClaudeTabSnapshotModel.self, from: Data(json.utf8))
        #expect(model.tabs.first?.windowID == nil)
        // …and restores into the window in front, as before.
        let plan = TabRestorePlan.make(claude: model.tabs, layout: [], openTabKeys: [])
        #expect(plan.map(\.windowID) == [""])
    }

    @Test func aWeekOldWindowIsNoLongerOffered() {
        var layout = Self.threeWindows()
        layout.update(live: [], seenThisLaunch: [], now: Self.t0.addingTimeInterval(Layout.maxAge + 1))
        #expect(layout.tabs.isEmpty)
    }

    /// 2026-12-19: one conversation was open in two tabs and came back twice, two `claude` writing one transcript.
    @Test func aConversationInTwoTabsComesBackOnce() {
        let layout = Self.threeWindows()
        let plan = TabRestorePlan.make(
            claude: [Self.claude("S1", tab: "a1", window: "a1", order: 0), Self.claude("S1", tab: "a3", window: "a1", order: 1)],
            layout: layout.tabs.filter { $0.windowID == "a1" }, openTabKeys: [])
        #expect(plan.flatMap { $0.items.map(\.tabKey) } == ["a1", "a2"])
        #expect(plan.flatMap { $0.items.compactMap(\.sessionID) } == ["S1"])
    }
}
