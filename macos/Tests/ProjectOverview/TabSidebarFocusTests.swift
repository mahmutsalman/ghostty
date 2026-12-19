import AppKit
import Testing
@testable import Ghostty

/// 🎯 Focus (his ask 2026-12-16): ON keeps only his focus tabs; ON with none chosen never empties the list.
@MainActor
struct TabSidebarFocusTests {
    private func row(_ i: Int, focused: Bool) -> TabSidebarRow {
        TabSidebarRow(id: ObjectIdentifier(NSObject()), title: "t\(i)", color: .none, shortcut: "⌘\(i + 1)",
                      isSelected: false, index: i, note: nil, focused: focused)
    }

    @Test func focusOffShowsEverything() {
        let rows = [row(0, focused: true), row(1, focused: false)]
        #expect(TabSidebarFocus.visibleRows(rows, focusOn: false).count == 2)
    }

    @Test func focusOnKeepsOnlyFocusedWithTheirShortcuts() {
        let rows = [row(0, focused: false), row(1, focused: true), row(2, focused: false), row(3, focused: true)]
        let shown = TabSidebarFocus.visibleRows(rows, focusOn: true)
        #expect(shown.map(\.index) == [1, 3])
        #expect(shown.map(\.shortcut) == ["⌘2", "⌘4"])
    }

    @Test func focusOnWithNothingChosenNeverEmptiesTheList() {
        let rows = [row(0, focused: false), row(1, focused: false)]
        #expect(TabSidebarFocus.visibleRows(rows, focusOn: true).count == 2)
    }

    @Test func aDescriptionIsOneShortLine() {
        #expect(ClaudeSessionNames.clean("fixes the\nwheel  ") == "fixes the wheel")
    }
}
