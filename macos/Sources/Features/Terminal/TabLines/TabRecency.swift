import CoreGraphics
import Foundation

/// Custom fork: which tabs were used, and which one a touch of the second line goes to.
/// Pure rules, tested without a window. The same rules as WindowDeck's back line, for tabs.

/// How much and how recently one tab was used. The score halves every 24 hours, so "Most used" follows the week.
struct TabUse: Codable, Equatable {
    static let halfLife: TimeInterval = 24 * 3600
    var score: Double
    var last: Date

    func value(at now: Date) -> Double { score * pow(0.5, max(0, now.timeIntervalSince(last)) / Self.halfLife) }

    /// One visit counts 1, plus 1 for each 5 minutes stayed (at most 6).
    mutating func add(stayed: TimeInterval, now: Date) {
        score = value(at: now) + 1 + min(5, max(0, stayed) / 300)
        last = now
    }
}

enum TabRecency {
    /// Newest first. Tabs never used come last, in their own order, so a touch always has somewhere to go.
    static func recent<ID: Hashable>(_ tabs: [(id: ID, key: String)], uses: [String: TabUse]) -> [ID] {
        tabs.enumerated().sorted { a, b in
            let x = uses[a.element.key]?.last ?? .distantPast, y = uses[b.element.key]?.last ?? .distantPast
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element.id)
    }

    /// Only tabs with a score: "Most used" must not fill up with tabs he never opened.
    static func mostUsed<ID: Hashable>(_ tabs: [(id: ID, key: String)], uses: [String: TabUse], now: Date) -> [ID] {
        tabs.enumerated().filter { (uses[$0.element.key]?.score ?? 0) > 0 }.sorted { a, b in
            let x = uses[a.element.key]!.value(at: now), y = uses[b.element.key]!.value(at: now)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element.id)
    }

    /// `of` = how many tabs the touches go round: 2 → the one before (A ⇄ B); 3 → the one before that, so touching again
    /// goes A → C → B → A. No memory of its own: each switch makes the shown tab the newest.
    static func previous<ID: Hashable>(_ tabs: [(id: ID, key: String)], front: ID, uses: [String: TabUse], of: Int) -> ID? {
        let older = recent(tabs, uses: uses).filter { $0 != front }
        return older.isEmpty ? nil : older[min(max(of - 2, 0), older.count - 1)]
    }
}

/// Turns "this tab came to the front" into uses. A tab he only passes with ⌘⇧→ does not count.
struct TabVisits: Equatable {
    static let passing: TimeInterval = 0.5
    private(set) var uses: [String: TabUse]
    private(set) var key: String?
    private var since = Date.distantPast
    private var counted = false

    init(uses: [String: TabUse] = [:]) { self.uses = uses }

    /// `chosen`: a line, the card or the banner was touched, so it counts at once (the next touch may come quickly).
    mutating func arrive(_ new: String, now: Date, chosen: Bool) {
        if new != key {
            leave(now: now)
            (key, since, counted) = (new, now, false)
        }
        if chosen { count(now: now) } else { settle(now: now) }
    }

    /// Call again half a second after `arrive`. True when something changed.
    @discardableResult
    mutating func settle(now: Date) -> Bool {
        guard key != nil, !counted, now.timeIntervalSince(since) >= Self.passing else { return false }
        count(now: now)
        return true
    }

    /// A plain tab in which `claude` starts is from then on known by its conversation: its history goes along.
    mutating func rename(_ old: String, to new: String) {
        guard old != new else { return }
        if let use = uses.removeValue(forKey: old), (uses[new]?.last ?? .distantPast) < use.last { uses[new] = use }
        if key == old { key = new }
    }

    /// Old plain tabs are gone for good; without this the file would only grow.
    mutating func prune(now: Date, keep days: Double = 60) {
        uses = uses.filter { now.timeIntervalSince($0.value.last) < days * 86400 }
    }

    private mutating func count(now: Date) {
        guard let key else { return }
        uses[key, default: TabUse(score: 0, last: now)].last = now
        counted = true
    }

    private mutating func leave(now: Date) {
        guard let key, counted else { return }
        let stayed = now.timeIntervalSince(since)
        guard stayed >= 2, var use = uses[key] else { return }
        use.add(stayed: stayed, now: now)
        uses[key] = use
    }
}

/// One touch = one switch. 🔴 ONE of these for the whole app, never one per tab: every tab has its own view, so after a
/// switch a NEW line is already under the mouse, and a state of its own would fire again at once, for ever.
struct LineTouch: Equatable {
    private(set) var armed = true
    /// True once when the mouse comes onto the line; again only after it has left.
    mutating func tick(inside: Bool) -> Bool {
        guard inside else { armed = true; return false }
        defer { armed = false }
        return armed
    }
}

/// Where the two lines are in the strip at the left of the terminal. AppKit points, y up.
enum TabLinesGeometry {
    static let stripWidth: CGFloat = 14
    static let length: CGFloat = 76, gap: CGFloat = 18

    /// Both lines together sit in the middle of the height; in a very low window they get shorter, never overlap.
    static func lines(height: CGFloat) -> (card: CGRect, back: CGRect) {
        let one = max(20, min(length, (height - gap - 16) / 2)), all = one * 2 + gap
        let bottom = ((height - all) / 2).rounded()
        return (CGRect(x: 5, y: bottom + one + gap, width: 6, height: one), CGRect(x: 5, y: bottom, width: 6, height: one))
    }

    /// The bottom (orange) half goes round 3 tabs, the top (blue) half 2.
    static func count(atY y: CGFloat, line: CGRect) -> Int { y < line.midY ? 3 : 2 }

    /// What reacts is the whole width of the strip, so the mouse need not hit 6 points exactly.
    static func hot(_ line: CGRect) -> CGRect { CGRect(x: 0, y: line.minY - 4, width: stripWidth, height: line.height + 8) }
}
