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

        /// A new tab in the SAME window as this one, right after it. Bring My Last Tabs uses it
        /// to put a conversation back into the window it came from.
        case tabAfter(TerminalWindow)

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
        if case .clipboard = target {
            guard let command = command(forSessionID: sessionID) else { return false }
            copy(command)
            return true
        }
        return resumeInTab(sessionID: sessionID, workingDirectory: workingDirectory, in: target) != nil
    }

    /// Same as `resume`, but hands back the tab the conversation is starting in, for a caller that
    /// has to keep watching it (Restore Claude Tabs answers the folder-trust prompt there).
    /// `nil` for `.clipboard` and on failure.
    @MainActor
    static func resumeInTab(sessionID: String, workingDirectory: String? = nil, in target: Target) -> TerminalWindow? {
        guard let command = command(forSessionID: sessionID) else {
            logger.warning("refused to resume a session id that is not a UUID")
            return nil
        }

        switch target {
        case .clipboard:
            return nil

        case .tab(let window):
            guard sendToTab(command, in: window) else { return nil }
            restoreColor(of: sessionID, on: window)
            answerTrust(in: window, folder: workingDirectory, sessionID: sessionID)
            return window

        case .newTab, .newWindow, .tabAfter:
            guard let window = launch(command, directory: workingDirectory, target: target)
            else { return nil }
            restoreColor(of: sessionID, on: window)
            answerTrust(in: window, folder: workingDirectory, sessionID: sessionID)
            return window
        }
    }

    /// Convenience for the window, which has the whole summary in hand.
    @MainActor
    @discardableResult
    static func resume(_ summary: ClaudeTranscriptSummary, in target: Target) -> Bool {
        resume(sessionID: summary.id, workingDirectory: summary.resumeDirectory, in: target)
    }

    /// Open several conversations as the tabs of ONE new window, in the order given.
    ///
    /// For the morning after: Ghostty brought back one empty window, the eight conversations that
    /// were running in it are on disk, and resuming them one ⌘⇧C at a time is the chore.
    ///
    /// Returns how many were opened. Every id still goes through `command(forSessionID:)`, so the
    /// UUID guard is not bypassed by the batch path.
    @MainActor
    @discardableResult
    static func resumeInNewWindow(_ summaries: [ClaudeTranscriptSummary]) -> Int {
        guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return 0 }

        var window: NSWindow?
        var opened = 0
        for summary in summaries {
            guard let command = command(forSessionID: summary.id) else {
                logger.warning("refused to resume a session id that is not a UUID")
                continue
            }

            var config = Ghostty.SurfaceConfiguration()
            config.workingDirectory = existingDirectory(summary.resumeDirectory)
            config.initialInput = command + "\n"

            let controller: TerminalController?
            if let window {
                controller = TerminalController.newTab(ghostty, from: window, withBaseConfig: config)
            } else {
                controller = TerminalController.newWindow(
                    ghostty, withBaseConfig: config,
                    withParent: TerminalController.preferredParent?.window)
            }

            // `newTab` returns nil only for a parent in non-native fullscreen, after its own alert.
            // Stop there rather than stacking one alert per remaining session.
            guard let controller else { break }
            if window == nil { window = controller.window }
            if let tab = controller.window as? TerminalWindow {
                restoreColor(of: summary.id, on: tab)
                answerTrust(in: tab, folder: summary.resumeDirectory, sessionID: summary.id)
            }
            opened += 1
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return opened
    }

    // MARK: - Targets

    /// Open a tab (or window) that is already running the command.
    ///
    /// 🔴 `initialInput`, not `command`. `command` replaces the login shell, so `claude` would run
    /// without the PATH his `.zprofile` sets — the same reason `NewTerminalIntent` and the
    /// open-a-file path both use `initialInput`. And unlike typing into an existing surface there
    /// is no race: the core writes this to the pty as the subprocess starts.
    @MainActor
    private static func launch(_ command: String, directory: String?, target: Target) -> TerminalWindow? {
        guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return nil }

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = existingDirectory(directory)
        config.initialInput = command + "\n"

        var parent = TerminalController.preferredParent?.window
        if case .tabAfter(let window) = target { parent = window }
        let controller: TerminalController?
        if target.isNewWindow {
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
            return nil
        }

        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return controller.window as? TerminalWindow
    }

    /// A plain shell tab in `directory`, after `parent` in its window, or a new window when there
    /// is no parent. Bring My Last Tabs uses it for the tabs that were not running `claude`.
    /// Nothing is typed: the folder is surface configuration, like everywhere else here.
    @MainActor
    static func openShell(directory: String?, after parent: TerminalWindow?) -> TerminalWindow? {
        guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return nil }
        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = existingDirectory(directory)
        let controller: TerminalController?
        if let parent {
            controller = TerminalController.newTab(ghostty, from: parent, withBaseConfig: config)
        } else {
            controller = TerminalController.newWindow(
                ghostty, withBaseConfig: config,
                withParent: TerminalController.preferredParent?.window)
        }
        return controller?.window as? TerminalWindow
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

    /// Claude Code never saves trust for the home folder, so a resumed conversation stops at
    /// "Do you trust this folder?". Answer it — for the folder this conversation already ran in, and
    /// nothing else. See `ClaudeTrustAutoAnswer` for the rules that make that safe.
    @MainActor
    private static func answerTrust(in window: TerminalWindow, folder: String?, sessionID: String) {
        ClaudeTrustAutoAnswer.watch(window, folder: folder, label: String(sessionID.prefix(8)))
    }

    /// Custom fork (Slice 9): the conversation comes back in the colour it was last given, so an
    /// important session still looks important after the restart. A session with no colour leaves
    /// the tab as it is — that is not a request to clear a colour he already put on it.
    @MainActor
    private static func restoreColor(of sessionID: String, on window: TerminalWindow) {
        guard let color = ClaudeSessionColorStore.shared.color(for: sessionID) else { return }
        window.setUserTabColor(color)
    }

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
