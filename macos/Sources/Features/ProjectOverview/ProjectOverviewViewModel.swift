import AppKit
import Combine
import SwiftUI

/// Custom fork (Slice 6): one card in the Project Overview grid.
///
/// A **snapshot**, taken when the overview opens. Deliberately not a live view of the terminal: the
/// grid must not reshuffle under the cursor while you're reading it, and `SurfaceView.pwd` arrives
/// asynchronously after a surface is created, so a live-subscribing model would make cards twitch.
struct ProjectCard: Identifiable {
    let id: UUID
    let title: String
    let color: TerminalTabColor

    /// The terminal's working directory, or `nil` when it never reported one.
    let pwd: String?

    /// The key this card's note is stored under, or `nil` when there's no usable `pwd`.
    let noteKey: String?

    /// How many surfaces (splits) this tab holds. 1 for an unsplit tab.
    let splitCount: Int

    /// The tab to bring forward when this card is activated. Weak so a tab closed while the overview
    /// is open can't be resurrected by a stale reference.
    weak var window: NSWindow?

    var hasWorkingDirectory: Bool { noteKey != nil }

    /// Home-relative path for display, e.g. `~/Documents/MyCodingProjects`.
    var displayPath: String? { pwd?.abbreviatedPath }
}

@MainActor
final class ProjectOverviewViewModel: ObservableObject {
    @Published private(set) var cards: [ProjectCard] = []

    private let store = ProjectNoteStore.shared

    /// Rebuild the card list from the app's current terminals. Called every time the overview opens.
    func snapshot() {
        store.reloadIfChangedOnDisk()

        cards = Self.orderedTerminalWindows().compactMap { window in
            guard let controller = window.windowController as? TerminalController else { return nil }

            // A tab that has never been focused has no focusedSurface, so fall back to its first
            // split. focusedSurface keeps its last non-nil value when a window loses key, so
            // background tabs still report the surface you were actually working in.
            let surfaces = Array(controller.surfaceTree)
            let surface = controller.focusedSurface ?? surfaces.first

            // Treat an empty pwd exactly like a missing one: a program can report an empty OSC 7 to
            // say "I explicitly do not know my cwd".
            let pwd = surface?.pwd.flatMap { $0.isEmpty ? nil : $0 }

            return ProjectCard(
                id: surface?.id ?? UUID(),
                // Read titleOverride first: window.title is the *decorated* title (computeTitle adds
                // a bell glyph), so the override is the clean name the user chose.
                title: controller.titleOverride ?? window.title,
                color: (window as? TerminalWindow)?.tabColor ?? .none,
                pwd: pwd,
                noteKey: ProjectNoteStore.key(forPwd: pwd),
                splitCount: max(surfaces.count, 1),
                window: window)
        }
    }

    /// Terminal windows in a stable, human-meaningful order: grouped by window, and within a window
    /// in visual tab order. `NSApp.windows` alone is ordered by depth, which would scramble tabs.
    private static func orderedTerminalWindows() -> [NSWindow] {
        var ordered: [NSWindow] = []
        var seen = Set<ObjectIdentifier>()

        for window in NSApp.windows {
            guard window.windowController is TerminalController else { continue }
            for tab in window.tabGroup?.windows ?? [window] {
                guard tab.windowController is TerminalController else { continue }
                if seen.insert(ObjectIdentifier(tab)).inserted { ordered.append(tab) }
            }
        }

        return ordered
    }

    // MARK: - Notes

    func noteText(for card: ProjectCard) -> String {
        guard let key = card.noteKey else { return "" }
        return store.note(for: key).text
    }

    // MARK: - Activation

    /// Bring a card's tab forward and dismiss the overview.
    func jump(to card: ProjectCard) {
        guard let window = card.window else { return }

        // Flush before we lose focus: the debounce window plus a jump is otherwise a way to lose the
        // note you just typed.
        store.flushNow()

        ProjectOverviewController.shared.hide()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
