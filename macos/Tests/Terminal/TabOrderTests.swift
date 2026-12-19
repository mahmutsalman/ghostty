import Foundation
import Testing
@testable import Ghostty

/// Custom fork: tabs he drags stay where he puts them.
struct TabOrderTests {
    static func order(_ keys: String...) -> TabOrder { TabOrder(manual: true, keys: keys) }

    @Test func hisOrderWinsAndNewTabsComeLast() {
        #expect(Self.order("c", "a", "b").arranged(["a", "b", "new", "c"]) { $0 } == ["c", "a", "b", "new"])
        #expect(TabOrder().arranged(["a", "b"]) { $0 } == ["a", "b"])
    }

    @Test func tabsHeDoesNotSeeKeepTheirPlaces() {
        var o = Self.order("a", "hidden", "b", "other window", "c")
        o.place(["c", "a", "b"])
        #expect(o.keys == ["c", "hidden", "a", "other window", "b"])
    }

    @Test func aClosedTabComesBackToItsPlace() {
        var o = Self.order("a", "closed", "b")
        o.place(["b", "a"])
        #expect(o.arranged(["a", "b", "closed"]) { $0 } == ["b", "closed", "a"])
    }

    @Test func nothingIsLostOrDoubled() {
        var o = TabOrder()
        for _ in 0..<500 {
            let shown = (0..<20).map { "\($0)" }.shuffled().prefix(Int.random(in: 1...20))
            o.place(Array(shown))
            #expect(Set(o.keys).count == o.keys.count)
            #expect(o.keys.filter(Set(shown).contains) == Array(shown))
        }
    }

    @Test func thePlaceUnderTheMouse() {
        let l = TabBannerLayout(count: 14, available: 1040)
        for i in 0..<14 { let f = l.frame(i); #expect(l.index(at: CGPoint(x: f.midX, y: f.midY), count: 14) == i) }
        #expect(l.index(at: CGPoint(x: -50, y: -50), count: 14) == 0)
        #expect(l.index(at: CGPoint(x: 5000, y: 900), count: 13) == 12)
    }
}
