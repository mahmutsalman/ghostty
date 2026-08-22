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

    /// The terminal's working directory, or `nil` when it never reported one. Shown for orientation
    /// only — the note is keyed to the tab, not to this.
    let pwd: String?

    /// The key this card's note is stored under: the tab's stable `projectNoteID`.
    let noteKey: String

    /// How many surfaces (splits) this tab holds. 1 for an unsplit tab.
    let splitCount: Int

    /// The tab to bring forward when this card is activated. Weak so a tab closed while the overview
    /// is open can't be resurrected by a stale reference.
    weak var window: NSWindow?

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

    /// Live attachment lists, keyed the same way the store keys them. Mirrors `noteTexts`, and for
    /// the same reason: the store is not observable, so SwiftUI needs a published value.
    @Published var noteAttachments: [String: [ProjectAttachment]] = [:]

    /// Which attachment each session is currently showing.
    @Published var activeAttachmentIDs: [String: UUID] = [:]

    /// Set briefly when a paste finds no image on the pasteboard, so the card can say so. A silent
    /// no-op would read as "the feature is broken".
    @Published var pasteError: String?

    /// The card the arrow keys are pointing at.
    @Published var selection: UUID?

    /// Drives the note editors' `@FocusState`. Set to a card's id to put the caret in its note.
    @Published var focusedCard: UUID?

    /// How many columns the grid is currently laying out.
    ///
    /// Published and measured rather than a constant, because up/down arrow navigation has to move
    /// by exactly one row. It was hard-coded to 2; once the grid became responsive, a stale value
    /// here would send the selection to a card in the wrong row on every ↓ — the kind of bug that
    /// reads as "the arrow keys are broken" rather than as a layout constant.
    @Published var columnCount = 3

    /// Narrowest a card may be before the grid drops a column.
    static let minimumCardWidth: CGFloat = 300

    /// Columns that fit in `width`, clamped to something sane at both ends.
    static func columns(fittingWidth width: CGFloat) -> Int {
        let usable = width - 40   // the grid's own horizontal padding
        return max(2, min(4, Int(usable / minimumCardWidth)))
    }

    private let store = ProjectNoteStore.shared

    /// Rebuild the card list from the app's current terminals. Called every time the overview opens.
    func snapshot() {
        store.reloadIfChangedOnDisk()

        cards = Self.orderedTerminalWindows().compactMap { window in
            guard let controller = window.windowController as? TerminalController,
                  let terminalWindow = window as? TerminalWindow
            else { return nil }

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
                color: terminalWindow.tabColor,
                pwd: pwd,
                noteKey: SessionKey.resolve(for: terminalWindow),
                splitCount: max(surfaces.count, 1),
                window: window)
        }

        // Reload note text from the store for everything now on screen. Rebuilt from scratch so a
        // note edited elsewhere (or in another Ghostty instance) shows its current value.
        noteTexts = cards.reduce(into: [:]) { result, card in
            result[card.noteKey] = store.note(for: card.noteKey).text
        }
        noteAttachments = cards.reduce(into: [:]) { result, card in
            result[card.noteKey] = store.note(for: card.noteKey).attachments
        }
        activeAttachmentIDs = cards.reduce(into: [:]) { result, card in
            // Read through `activeAttachment` rather than the raw id, so a dangling id resolves to
            // the fallback image instead of showing an empty card.
            if let active = store.note(for: card.noteKey).activeAttachment {
                result[card.noteKey] = active.id
            }
        }
        pasteError = nil

        // Remember where each live session lives, so if its tab is closed the entry can still say
        // what it belonged to instead of showing a bare id.
        for card in cards {
            store.recordContext(
                projectPath: SessionKey.path(of: card.noteKey) ?? card.pwd,
                title: card.title,
                for: card.noteKey)
        }

        rebuildUnattached()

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

    /// Put the caret in the selected card's note.
    func focusSelectedNote() {
        guard let card = cards.first(where: { $0.id == selection }) else { return }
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
    /// disk write.
    func noteBinding(for card: ProjectCard) -> Binding<String> {
        let key = card.noteKey
        return Binding(
            get: { [weak self] in self?.noteTexts[key] ?? "" },
            set: { [weak self] text in
                guard let self else { return }
                self.noteTexts[key] = text
                self.store.setNoteText(text, for: key)
            })
    }

    // MARK: - Unattached sessions

    /// Stored sessions with no live tab: closed tabs, and everything written before keys carried a
    /// project. Listed in the overview so a session is never stranded with no way back.
    @Published private(set) var unattached: [UnattachedSession] = []

    struct UnattachedSession: Identifiable {
        let id: String          // the storage key
        let label: String
        let note: String
        let attachments: [ProjectAttachment]
        let updatedAt: Date
        var active: ProjectAttachment? {
            attachments.first
        }
    }

    private func rebuildUnattached() {
        let live = Set(cards.map(\.noteKey))
        unattached = store.unattachedKeys(excluding: live).map { key in
            let note = store.note(for: key)
            let label = note.projectPath?.abbreviatedPath
                ?? note.lastTitle
                ?? SessionKey.label(for: key)
            return UnattachedSession(
                id: key,
                label: label,
                note: note.text,
                attachments: note.attachments,
                updatedAt: note.updatedAt)
        }
    }

    /// Re-read one session's images from the store. Used when something outside the overview
    /// changed them — e.g. the ⌘B shortcut while the grid happens to be open.
    func reloadImages(for key: String) {
        let note = store.note(for: key)
        noteAttachments[key] = note.attachments
        activeAttachmentIDs[key] = note.activeAttachment?.id
    }

    /// Adopt a stored session into the selected tab.
    func adopt(_ session: UnattachedSession) {
        guard let card = cards.first(where: { $0.id == selection }) ?? cards.first else { return }
        store.rebind(from: session.id, to: card.noteKey)

        // Re-read everything for that card rather than patching it by hand: rebind merges, so the
        // result is not simply "the old note".
        let note = store.note(for: card.noteKey)
        noteTexts[card.noteKey] = note.text
        noteAttachments[card.noteKey] = note.attachments
        activeAttachmentIDs[card.noteKey] = note.activeAttachment?.id
        rebuildUnattached()
        SessionBackgroundController.shared.refresh(noteKey: card.noteKey)
    }

    // MARK: - Session images

    func attachments(for card: ProjectCard) -> [ProjectAttachment] {
        noteAttachments[card.noteKey] ?? []
    }

    func activeAttachment(for card: ProjectCard) -> ProjectAttachment? {
        let list = attachments(for: card)
        if let id = activeAttachmentIDs[card.noteKey],
           let match = list.first(where: { $0.id == id }) {
            return match
        }
        return list.first
    }

    /// Paste whatever image is on the clipboard onto the selected card.
    ///
    /// Called from `ProjectOverviewWindow.paste(_:)`, which only reaches us when a note editor is
    /// *not* first responder — so ⌘V into a focused note still pastes text.
    func pasteImageIntoSelection() {
        guard let card = cards.first(where: { $0.id == selection }) else { return }
        guard let attachment = SessionImageStore.shared.ingest(
            from: NSPasteboard.general, noteKey: card.noteKey)
        else {
            pasteError = "Nothing on the clipboard to add"
            NSSound.beep()
            return
        }

        // A motion clip whose original could not be kept still becomes an attachment -- it just
        // shows as a still. Say why, rather than leaving a VIDEO badge on something that never moves.
        pasteError = SessionImageStore.shared.takeLastSourceSkip()?.message
        store.addAttachment(attachment, for: card.noteKey)
        noteAttachments[card.noteKey, default: []].append(attachment)
        activeAttachmentIDs[card.noteKey] = attachment.id
        SessionBackgroundController.shared.refresh(noteKey: card.noteKey)
    }

    /// Ingest one or more files chosen from the picker or dropped onto a card.
    ///
    /// Goes through `ingest(url:)` rather than decoding to an `NSImage` here, so a `.gif` or `.mp4`
    /// keeps its motion instead of arriving as a flattened first frame.
    func addFiles(_ urls: [URL], to card: ProjectCard) {
        var added: ProjectAttachment?
        for url in urls {
            guard let attachment = SessionImageStore.shared.ingest(url: url, noteKey: card.noteKey)
            else { continue }
            store.addAttachment(attachment, for: card.noteKey)
            noteAttachments[card.noteKey, default: []].append(attachment)
            added = attachment
        }

        guard let added else {
            pasteError = SessionImageStore.shared.takeLastSourceSkip()?.message
                ?? "Couldn't read that file"
            NSSound.beep()
            return
        }
        pasteError = SessionImageStore.shared.takeLastSourceSkip()?.message
        // Make the last one active, matching what paste does: you added it to look at it.
        activeAttachmentIDs[card.noteKey] = added.id
        store.setActiveAttachment(added.id, for: card.noteKey)
        SessionBackgroundController.shared.refresh(noteKey: card.noteKey)
    }

    /// Remove the selected card's active image, for the Delete key.
    ///
    /// 🔴 Drops the JSON entry only — the file stays on disk (ADR-0004). That is what makes this
    /// safe to put on an unconfirmed keypress.
    func removeActiveImageFromSelection() {
        guard let card = cards.first(where: { $0.id == selection }),
              let active = activeAttachment(for: card)
        else {
            NSSound.beep()
            return
        }
        removeImage(active, from: card)
    }

    /// Ingest an image dropped onto a card.
    func addImage(_ image: NSImage, to card: ProjectCard) {
        guard let attachment = SessionImageStore.shared.ingest(image: image, noteKey: card.noteKey)
        else { return }
        store.addAttachment(attachment, for: card.noteKey)
        noteAttachments[card.noteKey, default: []].append(attachment)
        activeAttachmentIDs[card.noteKey] = attachment.id
        SessionBackgroundController.shared.refresh(noteKey: card.noteKey)
    }

    /// Make one of a session's images the one on screen.
    func setActive(_ attachment: ProjectAttachment, for card: ProjectCard) {
        activeAttachmentIDs[card.noteKey] = attachment.id
        store.setActiveAttachment(attachment.id, for: card.noteKey)
        SessionBackgroundController.shared.refresh(noteKey: card.noteKey)
    }

    /// Step through a session's images. Wraps, because a short strip you are cycling by keyboard is
    /// the one case where wrapping reads as convenience rather than as a bug.
    func cycleActiveImage(by offset: Int) {
        guard let card = cards.first(where: { $0.id == selection }) else { return }
        let list = attachments(for: card)
        guard list.count > 1 else { return }
        let current = list.firstIndex { $0.id == activeAttachment(for: card)?.id } ?? 0
        let next = ((current + offset) % list.count + list.count) % list.count
        setActive(list[next], for: card)
    }

    /// Detach an image from a session.
    ///
    /// 🔴 Removes the entry only. The file stays on disk, on purpose — see ADR-0004.
    func removeImage(_ attachment: ProjectAttachment, from card: ProjectCard) {
        store.removeAttachment(id: attachment.id, for: card.noteKey)
        noteAttachments[card.noteKey]?.removeAll { $0.id == attachment.id }
        if activeAttachmentIDs[card.noteKey] == attachment.id {
            activeAttachmentIDs[card.noteKey] = noteAttachments[card.noteKey]?.first?.id
        }
        SessionBackgroundController.shared.refresh(noteKey: card.noteKey)
    }

    /// Show an image in Finder, which is where pruning is meant to happen.
    func revealInFinder(_ attachment: ProjectAttachment) {
        let url = SessionImageStore.shared.url(for: attachment)
        NSWorkspace.shared.activateFileViewerSelecting([url])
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
