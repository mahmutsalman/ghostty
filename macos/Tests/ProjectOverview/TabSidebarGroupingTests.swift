import Foundation
import Testing
@testable import Ghostty

/// The vertical tab list groups tabs by the colour he gave them. A tab must appear exactly once,
/// in its colour's group, in tab order — a lost or duplicated row is a tab he cannot click.
struct TabSidebarGroupingTests {
    // ObjectIdentifier needs a live object; keep them alive for the test.
    static let objects = (0..<8).map { _ in NSObject() }

    static func row(_ i: Int, _ color: TerminalTabColor, selected: Bool = false) -> TabSidebarRow {
        .init(id: ObjectIdentifier(objects[i]), title: "tab \(i)", color: color,
              shortcut: i < 9 ? "⌘\(i + 1)" : nil, isSelected: selected, index: i)
    }

    @Test func coloursBecomeGroupsInOrderOfFirstAppearance_plainTabsLast() {
        // His bar: ⌘1 plain, ⌘2 lime, ⌘3 magenta, ⌘4 magenta, ⌘5 ember, ⌘6 lime, ⌘7 plain
        let rows = [
            Self.row(0, .none), Self.row(1, .limeVolt), Self.row(2, .magenta), Self.row(3, .magenta),
            Self.row(4, .ember), Self.row(5, .limeVolt), Self.row(6, .none),
        ]
        let sections = TabSidebarGrouping.sections(rows)
        #expect(sections.map(\.color) == [.limeVolt, .magenta, .ember, .none])
        #expect(sections.map { $0.rows.map(\.index) } == [[1, 5], [2, 3], [4], [0, 6]])
    }

    @Test func everyTabAppearsExactlyOnce() {
        let rows = (0..<8).map { Self.row($0, [.none, .azure, .crimson][$0 % 3]) }
        let shown = TabSidebarGrouping.sections(rows).flatMap(\.rows).map(\.index).sorted()
        #expect(shown == Array(0..<8))
    }

    @Test func noColoursMeansOnePlainList() {
        let rows = (0..<3).map { Self.row($0, .none) }
        let sections = TabSidebarGrouping.sections(rows)
        #expect(sections.count == 1)
        #expect(sections[0].rows.map(\.index) == [0, 1, 2])
    }

    @Test func theSelectedTabIsStillMarkedAfterGrouping() {
        let rows = [Self.row(0, .none), Self.row(1, .azure, selected: true), Self.row(2, .none)]
        let selected = TabSidebarGrouping.sections(rows).flatMap(\.rows).filter(\.isSelected)
        #expect(selected.map(\.index) == [1])
    }
}
