import Foundation

/// Custom fork: the order he dragged his tabs into (his ask 2026-12-19). Pure, tested without a window.
///
/// The tabs' windows never move for this: taking a window out of its tab group and back, with a running session in it, is a
/// risk for nothing. Only the list he sees, ⌘1–9 and next/previous tab follow this order.
struct TabOrder: Codable, Equatable {
    /// Off: ⭐, then colours, then plain (`TabBannerLayout.order`). The first drag turns it on.
    var manual = false
    /// Tab keys. They survive a restart, and tabs of every window are in one list: each window shows its own in this order.
    var keys: [String] = []

    static let limit = 400

    /// The open tabs in his order. One he never placed (a new tab) comes last.
    func arranged<T>(_ open: [T], key: (T) -> String) -> [T] {
        let rank = Dictionary(keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return open.enumerated().sorted { a, b in
            (rank[key(a.element)] ?? .max, a.offset) < (rank[key(b.element)] ?? .max, b.offset)
        }.map(\.element)
    }

    /// He sees these tabs, in this order. Tabs he does not see now (another window, hidden by Focus, closed) keep their places.
    mutating func place(_ shown: [String]) {
        let moving = Set(shown)
        var next = shown.makeIterator()
        keys = keys.compactMap { moving.contains($0) ? next.next() : $0 }
        while let key = next.next() { keys.append(key) }
        if keys.count > Self.limit { keys.removeFirst(keys.count - Self.limit) }
    }
}

extension TabBannerLayout {
    /// The place under the mouse while a tab is dragged: the nearest one, also from outside the banner.
    func index(at point: CGPoint, count: Int) -> Int {
        let column = min(perRow - 1, max(0, Int(point.x / (chipWidth + Self.gap))))
        let row = min(rows - 1, max(0, Int(point.y / (Self.rowHeight + Self.gap))))
        return min(max(count - 1, 0), row * perRow + column)
    }
}
