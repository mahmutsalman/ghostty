import Cocoa
import SwiftUI

/// Custom fork (Slice 6): the Project Overview — a grid of large cards, one per open terminal,
/// each showing the project's name, color, working directory and your note about it.
///
/// The tab bar compresses every project into a ~90px truncated strip: enough to *find* a tab, not
/// enough to answer "what was I doing here?". This is the answer to that, on ⌘⇧O.
///
/// Nibless on purpose — the window is 20 lines of code and skipping the .xib keeps this feature to
/// exactly two touched upstream files (MainMenu.xib + AppDelegate).
final class ProjectOverviewController: NSWindowController, NSWindowDelegate {
    static let shared = ProjectOverviewController()

    /// Exposed so `ProjectOverviewWindow` can route key events into it.
    private(set) var viewModel: ProjectOverviewViewModel?

    private init() {
        // .titled + .fullSizeContentView with a hidden title rather than .borderless: we still get
        // free dragging, a real close button, resizing and correct key-window behavior, while
        // looking chromeless.
        let window = ProjectOverviewWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize()),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = "Project Overview"
        window.identifier = NSUserInterfaceItemIdentifier("ProjectOverview")
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 640, height: 480)

        super.init(window: window)

        let viewModel = ProjectOverviewViewModel()
        self.viewModel = viewModel

        window.delegate = self

        let hostingView = NSHostingView(
            rootView: ProjectOverviewView().environmentObject(viewModel))
        // Without this the hosting view keeps its initial width when the window is resized smaller,
        // and the grid lays out wider than the window -- clipping the right-hand column.
        hostingView.autoresizingMask = [.width, .height]
        window.contentView = hostingView

        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func defaultSize() -> NSSize {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSSize(
            width: min(1200, visible.width * 0.8),
            height: min(900, visible.height * 0.85))
    }

    // MARK: - Functions

    func show() {
        // Snapshot before the window appears so the grid never renders a stale frame.
        viewModel?.snapshot()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        // The overview is the only place notes are edited, so closing it is the natural commit point.
        ProjectNoteStore.shared.flushNow()
        // orderOut, not close: the controller stays alive so reopening is instant.
        window?.orderOut(nil)
    }

    func toggle() {
        if window?.isVisible == true {
            hide()
        } else {
            show()
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        ProjectNoteStore.shared.flushNow()
    }

    func windowDidResignKey(_ notification: Notification) {
        // A floating overlay that lingers above other apps is a nuisance. Dismiss when focus leaves,
        // the same way Mission Control does.
        hide()
    }
}
