import AppKit

/// Custom fork: after Restore Claude Tabs, answer Claude Code's "Do you trust this folder?" prompt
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
/// - Only tabs Restore itself just opened, and only for `watchWindow` seconds.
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

    static let header = "Accessing workspace:"
    static let yesLabel = "Yes, I trust this folder"
    static let noLabel = "No, exit"

    /// Read the trust prompt off a screen, or `nil` if the screen is not showing one.
    static func parse(_ screen: String) -> Parsed? {
        guard let headerRange = screen.range(of: header, options: .backwards),
              screen.range(of: yesLabel) != nil
        else { return nil }

        // The folder is everything between the header and the next blank line. A long path wraps
        // onto several rows, so the rows are joined back together.
        let after = screen[headerRange.upperBound...]
        var pathRows: [String] = []
        var started = false
        for row in after.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if started { break } else { continue }
            }
            started = true
            pathRows.append(trimmed)
        }
        guard !pathRows.isEmpty else { return nil }

        var selection = Selection.unknown
        for row in after.split(separator: "\n") where row.contains("❯") {
            if row.contains(yesLabel) { selection = .yes }
            else if row.contains(noLabel) { selection = .no }
        }
        return Parsed(folder: pathRows.joined(), selection: selection)
    }

    /// The one decision per look at the screen.
    static func next(screen: String, expectedFolder: String) -> Step {
        guard let prompt = parse(screen) else { return .wait }
        let want = (expectedFolder as NSString).standardizingPath
        let have = (prompt.folder as NSString).standardizingPath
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
    static let watchWindow: TimeInterval = 45
    /// Ghostty caches a surface's text for 500 ms; acting again before the screen has caught up
    /// would act on a stale picture (a second ↓ would wrap round to "No").
    private static let settle: TimeInterval = 1.2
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
        if now > deadline {
            return stop(answered ? "answered" : "no trust prompt appeared")
        }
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
