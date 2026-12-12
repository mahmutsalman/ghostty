import Cocoa
import SwiftUI

/// Custom fork (Slice 8): the Claude Sessions window — every conversation Claude Code still has on
/// disk, grouped by day, searchable, resumable. ⌘⇧C.
///
/// The tab context menu answers "what ran in THIS tab", and only for sessions its hook watched
/// live. This answers the other question — "what have I been working on" — for all of them,
/// including the ten that died in the shutdown of 2026-09-06/07 before the hook existed.
///
/// Nibless, like `ProjectOverviewController`, so the feature touches exactly two upstream files
/// (MainMenu.xib + AppDelegate).
final class ClaudeSessionsController: NSWindowController, NSWindowDelegate {
    static let shared = ClaudeSessionsController()

    private(set) var viewModel: ClaudeSessionsViewModel?

    private init() {
        let window = ClaudeSessionsWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize()),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.title = "Claude Sessions"
        window.identifier = NSUserInterfaceItemIdentifier("ClaudeSessions")
        window.isReleasedWhenClosed = false

        // ⚠️ Deliberately NOT `.floating`, and deliberately no `windowDidResignKey -> hide()` —
        // both of which `ProjectOverviewController` does.
        //
        // Resuming activates a terminal window, so this window loses key status *as part of doing
        // its job*. Hiding on resign-key would make that ordering implicit and fragile, and it
        // would also tear the window away while `TerminalController.newTab` is putting up a sheet
        // on the parent window (it does, for a parent in non-native fullscreen). Dismissal is
        // explicit instead: Esc, or a resume that succeeded.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 660, height: 420)

        super.init(window: window)

        let viewModel = ClaudeSessionsViewModel()
        self.viewModel = viewModel
        window.delegate = self

        let hostingView = NSHostingView(
            rootView: ClaudeSessionsView().environmentObject(viewModel))
        // Required: without it the hosting view keeps its initial width and the rows clip when the
        // window is made narrower.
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
            width: min(1_040, visible.width * 0.7),
            height: min(880, visible.height * 0.85))
    }

    // MARK: - Functions

    func show() {
        // Open on the whole list, not on last time's search. ⌘⇧C is "what have I been working on",
        // and answering it with a stale filter reads as an empty store.
        viewModel?.query = ""
        viewModel?.notice = nil
        // Re-index before appearing: a conversation he was in ten seconds ago should be at the top.
        viewModel?.refresh()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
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

    func windowDidBecomeKey(_ notification: Notification) {
        // Catches a `claude` that started or exited in another tab while the window sat open, so
        // the LIVE pills are right whenever he comes back to it.
        viewModel?.refresh()
    }
}
