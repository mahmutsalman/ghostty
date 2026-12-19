import Foundation
import Testing
@testable import Ghostty

/// Custom fork: the rules behind the two lines (his ask 2026-12-19: "switch between my last 3 tabs").
struct TabRecencyTests {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)
    private let tabs: [(id: Int, key: String)] = [(1, "A"), (2, "B"), (3, "C"), (4, "D")]
    private var uses: [String: TabUse] {
        ["A": TabUse(score: 1, last: t), "B": TabUse(score: 9, last: t - 10), "C": TabUse(score: 3, last: t - 20)]
    }

    private func walk(_ of: Int, touches: Int) -> [Int] {
        var visits = TabVisits(uses: uses), front = 1, seen: [Int] = []
        visits.arrive("A", now: t, chosen: true)
        for i in 1...touches {
            front = TabRecency.previous(tabs, front: front, uses: visits.uses, of: of)!
            visits.arrive(tabs[front - 1].key, now: t + Double(i) * 0.2, chosen: true)     // quick touches
            seen.append(front)
        }
        return seen
    }

    @Test func blueSwapsTheLastTwo() { #expect(walk(2, touches: 5) == [2, 1, 2, 1, 2]) }
    @Test func orangeGoesRoundTheLastThree() { #expect(walk(3, touches: 6) == [3, 2, 1, 3, 2, 1]) }

    @Test func fewTabsStillWork() {
        #expect(TabRecency.previous(Array(tabs.prefix(2)), front: 1, uses: uses, of: 3) == 2)
        #expect(TabRecency.previous(Array(tabs.prefix(1)), front: 1, uses: uses, of: 2) == nil)
        #expect(TabRecency.previous(tabs, front: 1, uses: [:], of: 2) == 2)      // nothing known yet: the next tab
    }

    @Test func tabsOnlyPassedDoNotCount() {
        var v = TabVisits(uses: uses)
        v.arrive("A", now: t, chosen: true)
        v.arrive("B", now: t + 5, chosen: false); v.settle(now: t + 5.2)
        v.arrive("C", now: t + 5.2, chosen: false)
        v.arrive("D", now: t + 5.4, chosen: false)
        let counted = v.settle(now: t + 6)
        #expect(counted)
        #expect(TabRecency.previous(tabs, front: 4, uses: v.uses, of: 2) == 1)   // back to A, not to C or B
    }

    @Test func mostUsedIsByScoreAndLeavesOutUnusedTabs() {
        #expect(TabRecency.mostUsed(tabs, uses: uses, now: t) == [2, 3, 1])
        #expect(TabRecency.recent(tabs, uses: uses) == [1, 2, 3, 4])
    }

    @Test func stayingAddsToTheScore() {
        var v = TabVisits()
        v.arrive("A", now: t, chosen: true)
        v.arrive("B", now: t + 600, chosen: true)
        v.arrive("A", now: t + 601, chosen: true)
        #expect(v.uses["A"]!.score == 3)
        #expect(v.uses["B"]!.score == 0)                                          // one second is no visit
    }

    @Test func historyFollowsATabIntoItsConversation() {
        var v = TabVisits(uses: ["tab:1": TabUse(score: 4, last: t)])
        v.rename("tab:1", to: "conversation")
        #expect(v.uses == ["conversation": TabUse(score: 4, last: t)])
    }

    @Test func oldEntriesGo() {
        var v = TabVisits(uses: ["old": TabUse(score: 1, last: t - 61 * 86400), "new": TabUse(score: 1, last: t)])
        v.prune(now: t)
        #expect(Array(v.uses.keys) == ["new"])
    }

    @Test func oneTouchIsOneSwitch() {
        var touch = LineTouch()
        let fired = [true, true, true, false, true, true].map { touch.tick(inside: $0) }
        #expect(fired == [true, false, false, false, true, false])
    }

    @Test func linesNeverOverlapAndStayInside() {
        for h in stride(from: CGFloat(80), through: 1600, by: 20) {
            let l = TabLinesGeometry.lines(height: h)
            #expect(!TabLinesGeometry.hot(l.card).intersects(TabLinesGeometry.hot(l.back)), "height \(h)")
            #expect(l.back.minY >= 0 && l.card.maxY <= h, "height \(h)")
            #expect(l.card.minY > l.back.maxY)
            #expect(TabLinesGeometry.count(atY: l.back.minY + 2, line: l.back) == 3)
            #expect(TabLinesGeometry.count(atY: l.back.maxY - 2, line: l.back) == 2)
        }
    }
}
