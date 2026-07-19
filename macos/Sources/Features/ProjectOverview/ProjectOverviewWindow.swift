import Cocoa

/// Custom fork (Slice 6): the window hosting the Project Overview grid.
final class ProjectOverviewWindow: NSWindow {
    /// Required. A window with `.fullSizeContentView` and a hidden title still needs to accept key
    /// status explicitly, and without it the note editors would be unfocusable.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Esc dismisses.
    ///
    /// Handled here rather than in SwiftUI so it works even while a note editor is first responder —
    /// AppKit walks the responder chain up to the window for `cancelOperation(_:)`, so one press
    /// always closes, whether or not you're mid-note.
    override func cancelOperation(_ sender: Any?) {
        ProjectOverviewController.shared.hide()
    }
}
