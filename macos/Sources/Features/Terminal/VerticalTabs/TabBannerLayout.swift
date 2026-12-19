import CoreGraphics
import Foundation

/// Custom fork: where each tab goes in the banner at the top. Pure, tested without a window.
///
/// 🔴 Every chip has the SAME width, and only the NUMBER of tabs and the window's width decide the rows. Widths by title
/// would let a Claude spinner flip the banner between one and two rows, and each flip resizes every terminal.
struct TabBannerLayout: Equatable {
    static let rowHeight: CGFloat = 26, gap: CGFloat = 4, padding: CGFloat = 5
    static let minWidth: CGFloat = 120, maxWidth: CGFloat = 220
    static let visibleRows = 2

    var perRow: Int
    var rows: Int
    var chipWidth: CGFloat

    init(count: Int, available: CGFloat) {
        let count = max(count, 1), room = max(available, 60)
        let most = max(1, Int((room + Self.gap) / (Self.minWidth + Self.gap)))      // chips in a row at their smallest
        rows = (count + most - 1) / most
        // Two rows share the tabs evenly, so the names get all the width there is. More than that: as tight as allowed.
        perRow = rows <= Self.visibleRows ? (count + rows - 1) / rows : most
        chipWidth = min(Self.maxWidth, ((room - CGFloat(perRow - 1) * Self.gap) / CGFloat(perRow)).rounded(.down))
    }

    private static func height(rows: Int) -> CGFloat { CGFloat(rows) * (rowHeight + gap) - gap + padding * 2 }
    /// The banner's own height: at most two rows, the rest scrolls.
    var height: CGFloat { Self.height(rows: min(rows, Self.visibleRows)) }
    var contentHeight: CGFloat { Self.height(rows: rows) - Self.padding * 2 }

    func frame(_ i: Int) -> CGRect {
        CGRect(x: CGFloat(i % perRow) * (chipWidth + Self.gap), y: CGFloat(i / perRow) * (Self.rowHeight + Self.gap),
               width: chipWidth, height: Self.rowHeight)
    }

    /// ⭐ first (in the order he starred them), then colour groups in the order their first tab appears, then plain tabs.
    static func order<ID>(_ tabs: [(id: ID, starred: Date?, color: Int, index: Int)]) -> [ID] {
        let sorted = tabs.sorted { $0.index < $1.index }
        var group: [Int: Int] = [:]
        for tab in sorted where tab.color != 0 && tab.starred == nil && group[tab.color] == nil { group[tab.color] = group.count }
        func rank(_ t: (id: ID, starred: Date?, color: Int, index: Int)) -> (Int, Double, Int) {
            if let s = t.starred { return (0, s.timeIntervalSinceReferenceDate, t.index) }
            return t.color != 0 ? (1, Double(group[t.color]!), t.index) : (2, 0, t.index)
        }
        return sorted.sorted { rank($0) < rank($1) }.map(\.id)
    }
}
