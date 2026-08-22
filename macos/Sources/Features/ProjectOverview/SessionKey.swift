import AppKit
import Foundation

/// Custom fork: decides what a session's notes and images are attached *to*.
///
/// ## The history, because this has been wrong twice
///
/// **v1 keyed by working directory** (git-root resolved) and was ripped out. At the time the
/// workflow was: open a tab, run `claude` straight from `~`, and name the project in conversation.
/// Every tab therefore reported `~`, so every tab collided on one key and shared a single note —
/// typing in one card visibly changed another.
///
/// **v2 keyed by a per-tab UUID.** That killed the collision, but a note could only ever be found
/// again by the exact tab that made it. Close the tab and the note was stranded on disk forever.
///
/// **v3 (here) keys by project, and falls back to the tab.** The workflow changed: the project
/// directory is now entered before starting work, so the directory carries real information again.
/// The old failure is prevented explicitly rather than by hoping — see `homeIsNotAProject`.
///
/// ## The rule
///
/// 1. Resolve the tab's working directory to a **git root** if there is one, so `cd src/renderer`
///    does not change a session's identity.
/// 2. No git root? Use the directory itself.
/// 3. 🔴 Unless that directory is the **home directory** — that is precisely the v1 bug, where
///    every un-`cd`-ed tab looks identical. Home falls back to the tab.
/// 4. No directory reported at all (the shell has not sent OSC 7 yet)? Fall back to the tab.
///
/// Keys are prefixed so the two kinds can never collide and so a human reading `projects.json` can
/// see at a glance what an entry is bound to.
enum SessionKey {
    static let projectPrefix = "project:"
    static let tabPrefix = "tab:"

    /// The key a window's notes and images live under.
    static func resolve(for window: TerminalWindow) -> String {
        if let root = projectRoot(for: window) {
            return projectPrefix + root
        }
        return tabPrefix + window.projectNoteID.uuidString
    }

    /// The project a window is "in", or nil when it isn't in one.
    static func projectRoot(for window: TerminalWindow) -> String? {
        guard let controller = window.windowController as? BaseTerminalController else { return nil }
        let surface = controller.focusedSurface ?? Array(controller.surfaceTree).first
        guard let pwd = surface?.pwd, !pwd.isEmpty else { return nil }
        return projectRoot(forPath: pwd)
    }

    /// Resolve a path to the session-identifying directory, or nil if it identifies nothing.
    static func projectRoot(forPath path: String) -> String? {
        let standardized = (path as NSString).standardizingPath
        guard !homeIsNotAProject(standardized) else { return nil }

        if let gitRoot = gitRoot(forPath: standardized) {
            // A git root inside the home directory is still a real project; only home *itself* is
            // excluded. Re-check in case someone has `git init`-ed their home directory.
            return homeIsNotAProject(gitRoot) ? nil : gitRoot
        }

        return standardized
    }

    /// 🔴 The v1 bug in one function. `~` is where a shell starts, so it is the one directory that
    /// tells you nothing about which project a tab is for. Treating it as a project makes every
    /// un-`cd`-ed tab share a single note.
    private static func homeIsNotAProject(_ path: String) -> Bool {
        path == FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// Walk up looking for a `.git` entry. Pure filesystem work — no `git` subprocess, because this
    /// runs on the main thread every time a tab is focused or a shell reports a new directory.
    ///
    /// `.git` is checked with `fileExists` rather than `isDirectory` on purpose: in a worktree or a
    /// submodule it is a *file* containing a gitdir pointer, and those are still real checkouts.
    static func gitRoot(forPath path: String) -> String? {
        var current = URL(fileURLWithPath: path).standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

        // Bounded walk: stop at home or root so a deep path can't spin.
        for _ in 0..<64 {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return current.path
            }
            if current.path == home.path || current.path == "/" { return nil }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { return nil }
            current = parent
        }
        return nil
    }

    // MARK: - Display

    /// Whether a key is bound to a project (rather than to a single tab).
    static func isProject(_ key: String) -> Bool { key.hasPrefix(projectPrefix) }

    /// The path a project key points at.
    static func path(of key: String) -> String? {
        guard key.hasPrefix(projectPrefix) else { return nil }
        return String(key.dropFirst(projectPrefix.count))
    }

    /// A short, human label for a key — what the rescue row shows.
    static func label(for key: String) -> String {
        if let path = path(of: key) { return path.abbreviatedPath }
        if key.hasPrefix(tabPrefix) { return "a closed tab" }
        return "an older session"   // bare-UUID keys written before this scheme existed
    }
}
