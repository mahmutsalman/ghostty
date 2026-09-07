import AppKit
import OSLog

/// Custom fork (Slice 8): put a stored Claude Code conversation back in front of him.
///
/// One implementation, used by both the tab context menu and the ⌘⇧C window, because the
/// interesting parts are all safety rules and there must not be two versions of those.
enum ClaudeSessionResume {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: "ClaudeSessionResume")

    enum Target {
        /// A brand-new tab. The default, because it is the only target that cannot type into
        /// something that is already running.
        case newTab

        /// A brand-new window, for when he wants it side by side with what he is doing.
        case newWindow

        /// The tab he is looking at. Refuses when a `claude` is already live there.
        case tab(TerminalWindow)

        /// Just the command, on the clipboard. Also the fallback for every failure below —
        /// whatever else goes wrong, he ends up holding the thing he asked for.
        case clipboard
    }

    /// The command to resume a conversation, or `nil` if the id is not a session id.
    ///
    /// 🔴 The guard and the interpolation live in one function deliberately. This id was read out
    /// of a file on disk — a transcript filename, or a JSON file written by a shell hook — and the
    /// `UUID` check is the entire reason it is safe to put into a command line. Splitting them
    /// would let a future caller build the command without the check.
    static func command(forSessionID id: String) -> String? {
        guard UUID(uuidString: id) != nil else { return nil }
        return "claude --resume \(id)"
    }

    @MainActor
    @discardableResult
    static func resume(sessionID: String, workingDirectory: String? = nil, in target: Target) -> Bool {
        guard let command = command(forSessionID: sessionID) else {
            logger.warning("refused to resume a session id that is not a UUID")
            return false
        }

        switch target {
        case .clipboard:
            copy(command)
            return true

        case .tab(let window):
            return sendToTab(command, in: window)

        case .newTab, .newWindow:
            return launch(command, directory: workingDirectory, newWindow: target.isNewWindow)
        }
    }

    /// Convenience for the window, which has the whole summary in hand.
    @MainActor
    @discardableResult
    static func resume(_ summary: ClaudeTranscriptSummary, in target: Target) -> Bool {
        resume(sessionID: summary.id, workingDirectory: summary.resumeDirectory, in: target)
    }

    // MARK: - Targets

    /// Open a tab (or window) that is already running the command.
    ///
    /// 🔴 `initialInput`, not `command`. `command` replaces the login shell, so `claude` would run
    /// without the PATH his `.zprofile` sets — the same reason `NewTerminalIntent` and the
    /// open-a-file path both use `initialInput`. And unlike typing into an existing surface there
    /// is no race: the core writes this to the pty as the subprocess starts.
    @MainActor
    private static func launch(_ command: String, directory: String?, newWindow: Bool) -> Bool {
        guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return false }

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = existingDirectory(directory)
        config.initialInput = command + "\n"

        let parent = TerminalController.preferredParent?.window
        let controller: TerminalController?
        if newWindow {
            controller = TerminalController.newWindow(
                ghostty, withBaseConfig: config, withParent: parent)
        } else {
            // With no parent this falls through to `newWindow` on its own, so "no terminal window
            // is open" needs no special case here.
            controller = TerminalController.newTab(ghostty, from: parent, withBaseConfig: config)
        }

        guard let controller else {
            // `newTab` returns nil only for a parent in non-native fullscreen, where it has already
            // put up its own alert. Don't explain it twice — just leave him the command.
            copy(command)
            return false
        }

        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// Type the command into a tab that already exists.
    ///
    /// ⚠️ This is the one path that can land somewhere unintended: nothing in the app can ask a
    /// surface what program is in the foreground, so if the tab is sitting in an editor this
    /// becomes text in a buffer. It is why `.newTab` is the default and this is opt-in.
    @MainActor
    private static func sendToTab(_ command: String, in window: TerminalWindow) -> Bool {
        // Resuming into a tab that is already having the conversation would type the command in as
        // a prompt. The registry is the only thing that knows, so ask it.
        guard !ClaudeSessionRegistry.shared.hasRunningClaude(in: window) else {
            NSSound.beep()
            return false
        }
        guard let controller = window.windowController as? BaseTerminalController,
              let surface = controller.focusedSurface ?? Array(controller.surfaceTree).first,
              let model = surface.surfaceModel
        else { return false }

        // Show the tab, or the command runs somewhere he cannot see.
        window.makeKeyAndOrderFront(nil)
        model.sendText(command + "\r")
        return true
    }

    // MARK: - Helpers

    /// 🔴 Never types `cd`. A transcript's directory is a path read from JSON; passing it as surface
    /// configuration lets the core `chdir` before the shell starts, so it never reaches a shell as
    /// text and needs no quoting. A tab that already exists keeps whatever directory it is in —
    /// `claude --resume` resolves by id, so there is nothing to fix.
    private static func existingDirectory(_ path: String?) -> String? {
        guard let path else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            // The project was moved or deleted. Inherit the parent's directory instead of failing:
            // the conversation is still resumable, it just starts somewhere else.
            return nil
        }
        return path
    }

    private static func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }
}

extension ClaudeSessionResume.Target {
    fileprivate var isNewWindow: Bool {
        if case .newWindow = self { return true }
        return false
    }
}
