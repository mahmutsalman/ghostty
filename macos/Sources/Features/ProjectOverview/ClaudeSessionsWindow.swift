import Cocoa

/// Custom fork (Slice 8): the window hosting the Claude Sessions list.
///
/// Key handling is split between here and SwiftUI, on purpose:
///
///   * ↑ / ↓ / Return while the caret is in the search field are handled in SwiftUI, with
///     `onMoveCommand`/`onSubmit` — the pattern the command palette already proved works at this
///     app's 13.0 deployment target (SwiftUI's `onKeyPress` is macOS 14+).
///   * ⌘-modified keys are handled here. `keyDown` never sees them: AppKit routes command keys
///     through `performKeyEquivalent` and beeps if nobody claims them — the same scar that
///     `ProjectOverviewWindow.performKeyEquivalent` documents for ⌘V.
///   * Esc is handled here so it closes the window whether or not he is mid-query.
final class ClaudeSessionsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        ClaudeSessionsController.shared.hide()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let viewModel = ClaudeSessionsController.shared.viewModel else {
            return super.performKeyEquivalent(with: event)
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()

        // ⌘↩ — a new window instead of a new tab.
        if flags == .command, Self.isReturn(event) {
            viewModel.resumeSelected(in: .newWindow)
            return true
        }

        // ⌥↩ — into the tab he was last in. Not the default: nothing here can ask a surface what
        // program is in the foreground, so this can type into an editor.
        if flags == .option, Self.isReturn(event) {
            guard let window = TerminalController.preferredParent?.window as? TerminalWindow else {
                NSSound.beep()
                return true
            }
            viewModel.resumeSelected(in: .tab(window))
            return true
        }

        // ⌘S — star / unstar the selected row (a favourite opens with ⌘⇧L).
        if flags == .command, key == "s" {
            viewModel.toggleFavorite()
            return true
        }

        // ⌘C — the command, on the clipboard, for when he wants to run it somewhere else.
        //
        // Only when he has not selected text in the search field, so ⌘C still copies text.
        if flags == .command, key == "c", !hasTextSelection {
            viewModel.resumeSelected(in: .clipboard)
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    /// True when there is a text selection to copy, in which case ⌘C belongs to the text.
    private var hasTextSelection: Bool {
        guard let editor = firstResponder as? NSTextView else { return false }
        return editor.selectedRange().length > 0
    }

    /// Return (36) and the numeric keypad's Enter (76) — the same two codes
    /// `ProjectOverviewWindow` treats as one key.
    private static func isReturn(_ event: NSEvent) -> Bool {
        event.keyCode == 36 || event.keyCode == 76
    }
}
