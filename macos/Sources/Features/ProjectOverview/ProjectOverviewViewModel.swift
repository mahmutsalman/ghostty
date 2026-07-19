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

    /// Live note text, keyed the same way the store keys it.
    ///
    /// The editors bind here rather than straight through to `ProjectNoteStore` because the store is
    /// not observable: SwiftUI needs a published value to re-render from as you type. The store is
    /// written through on every edit and is still the source of truth across sessions.
    ///
    /// Two tabs open on the same project share a key, so editing one card updates the other live.
    @Published var noteTexts: [String: String] = [:]

    /// The card the arrow keys are pointing at.
    @Published var selection: UUID?

    /// Drives the note editors' `@FocusState`. Set to a card's id to put the caret in its note.
    @Published var focusedCard: UUID?

    /// The grid is two columns, so up/down move by two. Lives here because the key handling that
    /// needs it is in AppKit, not in the view.
    static let columnCount = 2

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

        // Reload note text from the store for everything now on screen. Rebuilt from scratch so a
        // note edited elsewhere (or in another Ghostty instance) shows its current value.
        noteTexts = cards.reduce(into: [:]) { result, card in
            guard let key = card.noteKey else { return }
            result[key] = store.note(for: key).text
        }

        focusedCard = nil
        // Keep the previous selection if that tab is still open, so reopening the overview doesn't
        // dump you back at the top of the grid.
        if selection == nil || !cards.contains(where: { $0.id == selection }) {
            selection = cards.first?.id
        }
    }

    // MARK: - Keyboard

    /// Move the selection by `offset` positions, clamped at both ends.
    ///
    /// Clamped rather than wrapping: in a wall of similar-looking cards, jumping from the last back
    /// to the first reads as a bug rather than a feature.
    func moveSelection(by offset: Int) {
        guard !cards.isEmpty else { return }
        let current = cards.firstIndex { $0.id == selection } ?? 0
        let target = max(0, min(cards.count - 1, current + offset))
        selection = cards[target].id
    }

    /// Jump to whichever card is selected.
    func activateSelection() {
        guard let card = cards.first(where: { $0.id == selection }) else { return }
        jump(to: card)
    }

    /// Put the caret in the selected card's note. No-op for a card that can't hold one.
    func focusSelectedNote() {
        guard let card = cards.first(where: { $0.id == selection }), card.hasWorkingDirectory
        else { return }
        focusedCard = card.id
    }

    /// Jump to the card whose note is currently being edited (⌘Return). Falls back to the selection
    /// so the shortcut still works if focus tracking ever misses a click.
    func activateFocusedNote() {
        let id = focusedCard ?? selection
        guard let id, let card = cards.first(where: { $0.id == id }) else { return }
        jump(to: card)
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

    /// A binding for a card's note editor. Writes through to the store, which debounces the actual
    /// disk write. Cards with no working directory get a constant empty binding — there is nowhere
    /// to persist their note, and the card renders an explanation instead of an editor.
    func noteBinding(for card: ProjectCard) -> Binding<String> {
        guard let key = card.noteKey else { return .constant("") }
        return Binding(
            get: { [weak self] in self?.noteTexts[key] ?? "" },
            set: { [weak self] text in
                guard let self else { return }
                self.noteTexts[key] = text
                self.store.setNoteText(text, for: key)
            })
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
