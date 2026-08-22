import Cocoa

/// Custom fork (Slice 6): the window hosting the Project Overview grid.
///
/// Keyboard navigation lives here rather than in SwiftUI for two reasons. SwiftUI's `onKeyPress` is
/// macOS 14+ and this app deploys to 13.0; and the one thing the handler must get right — "is the
/// user typing in a note right now?" — is a first-responder question, which AppKit can answer
/// directly and SwiftUI can only approximate.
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

    override func keyDown(with event: NSEvent) {
        if handle(event) { return }
        super.keyDown(with: event)
    }

    /// ⌘V attaches the clipboard image to the selected card.
    ///
    /// 🔴 Intercepted here, at the window's key-equivalent stage, and **not** as a `case .v` in
    /// `handle(_:)` nor as a `paste(_:)` responder method. Both of those were tried and neither
    /// fires:
    ///
    ///   * `keyDown` never sees a command-modified key — AppKit routes those through
    ///     `performKeyEquivalent` and beeps if nobody claims them.
    ///   * `paste(_:)` on the window is never reached, because `MainMenu.xib` binds `paste:` to
    ///     First Responder and menu validation resolves against a SwiftUI responder inside the
    ///     `NSHostingView`, which answers "disabled". A disabled menu item swallows the shortcut
    ///     before the window ever gets a look.
    ///
    /// Returning `false` while a note editor is first responder is what keeps ⌘V pasting **text**
    /// into a focused note: the event carries on to the normal machinery, where `NSTextView`
    /// handles it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            guard !isEditingNote,
                  let viewModel = ProjectOverviewController.shared.viewModel,
                  viewModel.selection != nil
            else { return super.performKeyEquivalent(with: event) }
            viewModel.pasteImageIntoSelection()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// True when the caret is in a note editor, in which case arrows and Return belong to the text.
    private var isEditingNote: Bool {
        firstResponder is NSTextView
    }

    /// Returns true when the event was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let viewModel = ProjectOverviewController.shared.viewModel else { return false }

        let key = KeyCode(rawValue: event.keyCode)
        let command = event.modifierFlags.contains(.command)

        if isEditingNote {
            // Inside a note, only ⌘Return is ours: it finishes the note and jumps, so you can write
            // the reminder and go without reaching for the mouse. Everything else — including plain
            // Return, which must stay a newline — belongs to the editor.
            guard command, key == .return || key == .enter else { return false }
            viewModel.activateFocusedNote()
            return true
        }

        // ⌥←/⌥→ steps through the selected session's images. Plain arrows still move the card
        // selection, so there is no conflict.
        if event.modifierFlags.contains(.option), key == .leftArrow || key == .rightArrow {
            viewModel.cycleActiveImage(by: key == .rightArrow ? 1 : -1)
            return true
        }

        switch key {
        case .upArrow:
            viewModel.moveSelection(by: -viewModel.columnCount)
        case .downArrow:
            viewModel.moveSelection(by: viewModel.columnCount)
        case .leftArrow:
            viewModel.moveSelection(by: -1)
        case .rightArrow:
            viewModel.moveSelection(by: 1)
        case .return, .enter:
            viewModel.activateSelection()
        case .tab:
            viewModel.focusSelectedNote()
        case .delete, .forwardDelete:
            // Removes the entry, never the file (ADR-0004), which is what makes an unconfirmed
            // keypress acceptable here. A confirmation sheet for a reversible action would just be
            // a dialog to dismiss ten times while tidying up a session's images.
            viewModel.removeActiveImageFromSelection()
        default:
            return false
        }

        return true
    }

    private enum KeyCode: UInt16 {
        case `return` = 36
        case tab = 48
        case delete = 51
        case enter = 76
        case forwardDelete = 117
        case leftArrow = 123
        case rightArrow = 124
        case downArrow = 125
        case upArrow = 126
    }
}
