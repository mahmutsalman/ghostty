import Foundation
import Testing
@testable import Ghostty

/// Custom fork: notes, pictures and voice of a tab never show up on another one.
struct TabMemoTests {
    static func owner(_ tab: String, running: String? = nil, coming: String? = nil, last: String? = nil, elsewhere: Bool = false) -> TabMemoOwner {
        TabMemoOwner(tab: tab, running: running, coming: coming, last: last, lastIsElsewhere: elsewhere)
    }
    static func memo(_ conversations: [String], tab: String, text: String = "x", at: Double = 0) -> TabMemo {
        let t = Date(timeIntervalSince1970: at)
        return TabMemo(conversations: conversations, tab: tab, title: nil, createdAt: t, updatedAt: t, text: text)
    }

    @Test func twoTabsInOneProjectHaveTheirOwn() {
        let i = TabMemoIndex(memos: ["f": Self.memo(["A"], tab: "t1")])
        #expect(i.folder(for: Self.owner("t1", running: "A")) == "f")
        #expect(i.folder(for: Self.owner("t2", running: "B")) == nil)
    }

    @Test func itFollowsTheConversationIntoAnyTab() {
        let i = TabMemoIndex(memos: ["f": Self.memo(["A"], tab: "t1")])
        #expect(i.folder(for: Self.owner("new tab", running: "A")) == "f")
        // After a restart: the tab is a shell, the conversation is on its way.
        #expect(i.folder(for: Self.owner("new tab", coming: "A")) == "f")
        // Claude has ended, the tab is still about it.
        #expect(i.folder(for: Self.owner("t1", last: "A")) == "f")
        #expect(i.folder(for: Self.owner("t1", last: "A", elsewhere: true)) == nil)
    }

    @Test func whatRunsNowWinsOverWhatRanBefore() {
        let i = TabMemoIndex(memos: ["a": Self.memo(["A"], tab: "t"), "b": Self.memo(["B"], tab: "t")])
        #expect(i.folder(for: Self.owner("t", running: "B", coming: "A", last: "A")) == "b")
        // A new conversation in a tab that had one starts empty.
        #expect(i.folder(for: Self.owner("t", running: "C", last: "A")) == nil)
    }

    @Test func startingClaudeTakesTheTabsNotesAlongOnce() {
        var i = TabMemoIndex(memos: ["f": Self.memo([], tab: "t")])
        #expect(i.folder(for: Self.owner("t")) == "f" && i.adopt(Self.owner("t")) == nil)
        #expect(i.adopt(Self.owner("t", running: "A")) == "f")
        #expect(i.adopt(Self.owner("t", running: "A")) == nil)
        #expect(i.folder(for: Self.owner("t", running: "B")) == nil && i.folder(for: Self.owner("other")) == nil)
    }

    @Test func clearCanTakeThemAlongWhenHeAsks() {
        var i = TabMemoIndex(memos: ["f": Self.memo(["A"], tab: "t")])
        i.carry("f", to: Self.owner("t", running: "B")); i.carry("f", to: Self.owner("t", running: "B"))
        #expect(i.memos["f"]?.conversations == ["A", "B"])
    }

    @Test func folderNamesAreSafeAndNeverTaken() {
        let o = Self.owner("tab:11112222-3333", running: "3a259097-12c9")
        let n = TabMemoIndex.folderName(title: "✳ ../Fix: the /etc thing", owner: o, day: "2026-12-19") { _ in false }
        #expect(n == "2026-12-19 Fix the etc thing 3a259097")
        #expect(TabMemoIndex.folderName(title: nil, owner: Self.owner("tab:11112222-3333"), day: "d") { _ in false } == "d 11112222")
        #expect(TabMemoIndex.folderName(title: nil, owner: o, day: "d") { $0 == "d 3a259097" } == "d 3a259097 2")
    }

    @Test func aRemovedPictureIsOnlyHidden() throws {
        var m = Self.memo(["A"], tab: "t", text: " ")
        m.items = [.init(kind: .image, file: "a.png", addedAt: Date(timeIntervalSince1970: 5))]
        #expect(!m.isEmpty)
        m.items[0].removedAt = Date(timeIntervalSince1970: 9)
        #expect(m.isEmpty && m.items.count == 1)
        #expect(try JSONDecoder().decode(TabMemo.self, from: JSONEncoder().encode(m)) == m)
    }
}
