import Foundation
import Testing
@testable import Ghostty

/// Custom fork: the tab banner (his choice 2026-12-19: wrap to 2 rows, favourites first).
struct TabBannerLayoutTests {
    @Test func everyChipIsInsideAndNoneOverlap() {
        for width in stride(from: CGFloat(200), through: 2400, by: 37) {
            for n in 1...40 {
                let l = TabBannerLayout(count: n, available: width), f = (0..<n).map(l.frame)
                #expect(f.allSatisfy { $0.minX >= 0 && $0.maxX <= width && $0.maxY <= l.contentHeight }, "\(n) tabs at \(width)")
                for i in 1..<max(n, 2) where i < n { #expect(!f[i].intersects(f[i - 1])) }
                #expect(l.height <= TabBannerLayout(count: 40, available: 200).height)
            }
        }
    }

    @Test func hisFourteenTabsTakeTwoReadableRows() {
        let l = TabBannerLayout(count: 14, available: 1040)
        #expect(l.rows == 2 && l.perRow == 7 && l.chipWidth >= 120)
        #expect(TabBannerLayout(count: 5, available: 1040).rows == 1)
        #expect(TabBannerLayout(count: 25, available: 1040).rows == 4)           // the last two scroll
    }

    @Test func favouritesThenColoursThenPlain() {
        let t = Date(timeIntervalSince1970: 0)
        let tabs: [(id: String, starred: Date?, color: Int, index: Int)] = [
            ("plain", nil, 0, 0), ("red1", nil, 5, 1), ("star2", t + 9, 0, 2), ("blue", nil, 3, 3), ("red2", nil, 5, 4), ("star1", t, 3, 5),
        ]
        #expect(TabBannerLayout.order(tabs) == ["star1", "star2", "red1", "red2", "blue", "plain"])
    }
}
