import AppKit

/// Custom fork: after resuming a conversation, answer Claude Code's "Do you trust this folder?" prompt
/// in each restored tab, so a restore is really one click.
///
/// ## Why it asks every time
///
/// Claude Code saves the trust answer per project folder, except for the HOME folder: there "Yes
/// lasts for this session only". He starts every conversation from `~`, so every resumed one
/// asks again. There is no flag or setting that turns this off for home, and editing
/// `~/.claude.json` to fake it would work against Claude Code's own design.
///
/// ## What makes answering it safe
///
/// - Only tabs `ClaudeResumeQueue` just started a conversation in, and only until that one is running.
/// - Only when the screen shows THIS prompt for EXACTLY the folder the conversation already ran in.
///   A prompt for any other folder is left alone for him to answer.
/// - ↓ is pressed only while "No, exit" is selected; ⏎ only once the screen shows
///   "Yes, I trust this folder" selected. It reads the screen before every key, so it can never
///   confirm "No", and never type into a conversation that is already running.
enum ClaudeTrustPrompt {
    enum Selection: Equatable { case no, yes, unknown }

    struct Parsed: Equatable {
        let folder: String
        let selection: Selection
    }

    enum Step: Equatable {
        case wait
        case pressDown
        case pressEnter
        case leaveAlone(String)
    }

    static let yesLabel = "Yes, I trust this folder"
    static let noLabel = "No, exit"

    /// Read the trust prompt off a screen, or `nil` if the screen is not showing one.
    ///
    /// 🔴 Never by its headline. Claude Code 2.1.35x changed "Accessing workspace:" to "Trust this folder?", and from that day
    /// nothing was answered: five tabs waited eight minutes (2026-12-19). What is needed to answer safely is the two choices
    /// and the folder, so only those are read: the choices side by side at the END of the screen, the folder above them.
    static func parse(_ screen: String) -> Parsed? {
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        func choice(_ row: String) -> String {
            row.hasPrefix("❯") ? row.dropFirst().trimmingCharacters(in: .whitespaces) : row
        }
        guard let yes = rows.lastIndex(where: { choice($0) == yesLabel }),
              let no = rows.lastIndex(where: { choice($0) == noLabel }),
              abs(yes - no) <= 2,
              rows[(max(yes, no) + 1)...].filter({ !$0.isEmpty }).count <= 2
        else { return nil }

        // The folder is a paragraph that starts with "/". A long path wraps onto several rows: join them.
        let above = rows[..<min(yes, no)]
        guard let start = above.indices.last(where: { i in
            above[i].hasPrefix("/") && (i == 0 || above[i - 1].isEmpty)
        }) else { return nil }
        let folder = above[start...].prefix { !$0.isEmpty }.joined()

        let onYes = rows[yes].hasPrefix("❯"), onNo = rows[no].hasPrefix("❯")
        return Parsed(folder: folder, selection: onYes == onNo ? .unknown : onYes ? .yes : .no)
    }

    /// The one decision per look at the screen.
    static func next(screen: String, expectedFolder: String) -> Step {
        guard let prompt = parse(screen) else { return .wait }
        let want = URL(fileURLWithPath: expectedFolder).resolvingSymlinksInPath().path
        let have = URL(fileURLWithPath: prompt.folder).resolvingSymlinksInPath().path
        guard have == want else { return .leaveAlone("prompt is for \(have), conversation ran in \(want)") }
        switch prompt.selection {
        case .yes: return .pressEnter
        case .no: return .pressDown
        case .unknown: return .leaveAlone("cannot tell which option is selected")
        }
    }
}

@MainActor
final class ClaudeTrustAutoAnswer {
    static let watchWindow: TimeInterval = 180
    /// Ghostty caches a surface's text for 500 ms; acting again before the screen has caught up
    /// would act on a stale picture (a second ↓ would wrap round to "No").
    private static let settle: TimeInterval = 0.8
    private static let maxDowns = 2

    private weak var window: TerminalWindow?
    private let folder: String
    private let label: String
    private let deadline: Date
    private var lastKey = Date.distantPast
    private var downs = 0
    private var answered = false
    private var timer: Timer?

    /// Live watchers, so they are not freed while their timer runs.
    private static var active: [ObjectIdentifier: ClaudeTrustAutoAnswer] = [:]

    static func watch(_ window: TerminalWindow, folder: String?, label: String) {
        guard let folder, !folder.isEmpty else {
            ClaudeTabSnapshot.shared.trace("  trust: \(label): no recorded folder, left for you")
            return
        }
        let watcher = ClaudeTrustAutoAnswer(window: window, folder: folder, label: label)
        active[ObjectIdentifier(watcher)] = watcher
        watcher.timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            Task { @MainActor in watcher.tick() }
        }
    }

    private init(window: TerminalWindow, folder: String, label: String) {
        self.window = window
        self.folder = folder
        self.label = label
        self.deadline = Date().addingTimeInterval(Self.watchWindow)
    }

    private func stop(_ why: String?) {
        timer?.invalidate()
        timer = nil
        if let why { ClaudeTabSnapshot.shared.trace("  trust: \(label): \(why)") }
        Self.active.removeValue(forKey: ObjectIdentifier(self))
    }

    private func tick() {
        guard let window,
              let controller = window.windowController as? BaseTerminalController,
              let view = controller.focusedSurface ?? Array(controller.surfaceTree).first,
              let surface = view.surfaceModel
        else { return stop("tab went away") }

        let now = Date()
        if ClaudeSessionRegistry.shared.hasRunningClaude(in: window) {
            return stop(answered ? "trusted \(folder)" : nil)       // the conversation is there: nothing left to answer
        }
        if now > deadline { return stop("gave up waiting for a trust prompt") }
        guard now.timeIntervalSince(lastKey) >= Self.settle else { return }

        let screen = view.cachedVisibleContents.get()
        switch ClaudeTrustPrompt.next(screen: screen, expectedFolder: folder) {
        case .wait:
            // Once answered, the prompt disappearing is the success signal.
            if answered { stop("trusted \(folder)") }
        case .pressDown:
            guard downs < Self.maxDowns else { return stop("↓ did not move the selection, left for you") }
            downs += 1
            press(.arrowDown, on: surface)
        case .pressEnter:
            guard !answered else { return }   // wait for the screen to show the prompt gone
            answered = true
            press(.enter, on: surface)
        case .leaveAlone(let why):
            stop("left for you: \(why)")
        }
    }

    private func press(_ key: Ghostty.Input.Key, on surface: Ghostty.Surface) {
        lastKey = Date()
        surface.sendKeyEvent(.init(key: key, action: .press))
        surface.sendKeyEvent(.init(key: key, action: .release))
    }
}
