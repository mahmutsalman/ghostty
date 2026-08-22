import Cocoa
import SwiftUI

/// Custom fork: the project's notes, on ⌘⇧↩, without leaving the tab you're in.
///
/// ⌘⇧O answers "which of my ten sessions is which?" — it is a grid, and its note editors are
/// deliberately caption-sized. This answers the different question "what was I doing *here*?", for
/// the one session in front of you, with room to actually write.
///
/// Both surfaces read and write the same `ProjectNoteStore` entry, keyed by `SessionKey`, so a note
/// typed here is the caption shown there.
@MainActor
final class SessionNotesController: NSWindowController, NSWindowDelegate {
    static let shared = SessionNotesController()

    private let model = SessionNotesModel()

    private init() {
        // A utility panel, not a window: it floats above the terminal it belongs to and hides when
        // Ghostty is not the active app, which is the behaviour of a notes pad rather than of a
        // document.
        let panel = SessionNotesPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 460),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.title = "Project Notes"
        panel.identifier = NSUserInterfaceItemIdentifier("SessionNotes")
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        // Deliberately NOT dismissed on resign-key, unlike the overview. The point of this panel is
        // to keep the note visible while you type in the terminal next to it; closing the moment
        // you click the terminal would make it useless for that.
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 380, height: 260)

        super.init(window: panel)

        panel.delegate = self

        let hostingView = NSHostingView(rootView: SessionNotesView().environmentObject(model))
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Functions

    func toggle() {
        if window?.isVisible == true {
            hide()
        } else {
            show()
        }
    }

    func show() {
        // Resolve the session from the key window *before* the panel takes key status, or we would
        // be asking which project the notes panel itself is in.
        guard let terminal = NSApp.keyWindow as? TerminalWindow
                ?? SessionBackgroundController.terminalWindows().first(where: { $0.isMainWindow })
                ?? SessionBackgroundController.terminalWindows().first
        else {
            NSSound.beep()
            return
        }

        model.bind(to: terminal)
        positionOverlapping(terminal)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        ProjectNoteStore.shared.flushNow()
        window?.orderOut(nil)
    }

    /// Open centred on the terminal the note belongs to, so with several windows across two screens
    /// the panel appears where you are looking rather than wherever it was last.
    private func positionOverlapping(_ terminal: NSWindow) {
        guard let window, !window.isVisible else { return }
        let host = terminal.frame
        let size = window.frame.size
        let origin = NSPoint(
            x: host.midX - size.width / 2,
            y: host.midY - size.height / 2)
        window.setFrameOrigin(origin)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        ProjectNoteStore.shared.flushNow()
    }
}

/// Esc closes and commits — the same contract as the overview, and it has to be handled at the
/// window because a text view is nearly always first responder here.
final class SessionNotesPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        SessionNotesController.shared.hide()
    }
}

/// The panel's state. Reads through to `ProjectNoteStore` on bind and writes through on every edit,
/// exactly like `ProjectOverviewViewModel` — the store is not observable, so SwiftUI needs a
/// published mirror to re-render from as you type.
@MainActor
final class SessionNotesModel: ObservableObject {
    @Published private(set) var noteKey = ""
    @Published private(set) var title = ""
    @Published private(set) var subtitle = ""
    @Published private(set) var isProject = false
    @Published private(set) var attachments: [ProjectAttachment] = []
    @Published private(set) var activeID: UUID?
    @Published private(set) var updatedAt: Date?

    @Published var text = "" {
        didSet {
            guard !isBinding, text != oldValue, !noteKey.isEmpty else { return }
            ProjectNoteStore.shared.setNoteText(text, for: noteKey)
        }
    }

    /// True while `bind` is populating, so loading a note from disk is not mistaken for the user
    /// typing it — which would write it straight back and bump `updatedAt` on every open.
    private var isBinding = false

    private weak var terminal: TerminalWindow?

    func bind(to window: TerminalWindow) {
        // Pick up anything another Ghostty instance (or the overview) wrote since we last looked.
        ProjectNoteStore.shared.reloadIfChangedOnDisk()

        terminal = window
        let key = SessionKey.resolve(for: window)
        let note = ProjectNoteStore.shared.note(for: key)

        isBinding = true
        defer { isBinding = false }

        noteKey = key
        text = note.text
        attachments = note.attachments
        activeID = note.activeAttachment?.id
        updatedAt = note.attachments.isEmpty && note.text.isEmpty ? nil : note.updatedAt
        isProject = SessionKey.isProject(key)

        if let path = SessionKey.path(of: key) {
            title = (path as NSString).lastPathComponent
            subtitle = path.abbreviatedPath
        } else {
            // A tab-keyed session: it isn't in a project, so say so rather than inventing a name.
            title = window.title
            subtitle = "this tab only — cd into a project to key notes to it"
        }
    }

    /// Switch which image marks this session, from the panel. The same action the ⌘B shortcut and
    /// the overview's thumbnail strip perform, so all three stay in step.
    func setActive(_ attachment: ProjectAttachment) {
        guard !noteKey.isEmpty else { return }
        ProjectNoteStore.shared.setActiveAttachment(attachment.id, for: noteKey)
        activeID = attachment.id
        SessionBackgroundController.shared.refresh(noteKey: noteKey)
        ProjectOverviewController.shared.viewModel?.reloadImages(for: noteKey)
    }

    /// Bring the overview up on this session, for the things the panel deliberately doesn't do
    /// (pasting, removing, adopting).
    func openOverview() {
        SessionNotesController.shared.hide()
        ProjectOverviewController.shared.show()
    }
}
