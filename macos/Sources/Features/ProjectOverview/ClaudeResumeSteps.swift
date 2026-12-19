import Foundation

/// Custom fork: what to do next in ONE tab whose conversation is coming back. Pure, so every rule is tested without a
/// window. `ClaudeResumeQueue` asks it a few times a second and does what it says.
///
/// Every step is checked before the next one: the command is typed at a ready prompt, ⏎ only once the command is on the
/// screen, and "done" only once that `claude` reported itself running.
enum ClaudeResumeSteps {
    enum Phase: Equatable {
        case queued          // plain prompt, its turn has not come
        case typed           // the command is on its way to the screen
        case started         // ⏎ pressed, `claude` is coming up
        case needsYou        // `claude` shows something we cannot answer
        case failed          // back at the prompt without a conversation
    }

    /// What can be seen of the tab now. `inPhase`: seconds since its phase began.
    struct Look: Equatable {
        var running = false           // this tab's `claude` reported itself
        var shellIdle = true          // the shell is the program in front
        var atPrompt = false          // the shell says its prompt is ready
        var commandShown = false      // the typed command is on the screen
        var asksSomething = false     // the screen ends in a question with choices
        var inPhase: TimeInterval = 0
        var tries = 0                 // how often the command was typed
    }

    enum Action: Equatable { case wait, type, pressEnter, done, askHim, giveUp }

    /// Not every shell tells us about its prompt: type anyway after this long. The terminal keeps what arrives early.
    static let promptPatience: TimeInterval = 4
    static let echoPatience: TimeInterval = 3
    static let maxTries = 3
    static let startPatience: TimeInterval = 3
    /// A question we do not answer becomes his after this long; a silent start much later (a 600 MB conversation is slow).
    static let questionPatience: TimeInterval = 8
    static let silentPatience: TimeInterval = 30

    static func next(_ phase: Phase, _ look: Look) -> Action {
        if look.running { return .done }
        switch phase {
        case .queued:
            guard look.shellIdle else { return .wait }              // he is using this tab: never type into a program
            return look.atPrompt || look.inPhase >= promptPatience ? .type : .wait
        case .typed:
            if look.commandShown { return .pressEnter }
            guard look.inPhase >= echoPatience else { return .wait }
            return look.tries < maxTries && look.shellIdle ? .type : .giveUp
        case .started:
            if look.shellIdle { return look.inPhase >= startPatience ? .giveUp : .wait }
            if look.asksSomething { return look.inPhase >= questionPatience ? .askHim : .wait }
            return look.inPhase >= silentPatience ? .askHim : .wait
        case .needsYou:
            return look.shellIdle ? .giveUp : .wait                 // he answered "No", or it ended
        case .failed:
            return .wait
        }
    }

    // MARK: - Whose turn

    /// Four `claude` starting together keep the Mac responsive; thirteen at once did not (2026-12-19). One that waits at a
    /// question does no work, so it does not count.
    static let together = 4
    /// His ask: "a half-second delay after each".
    static let pause: TimeInterval = 0.5

    static func mayStart(starting: Int, sinceLast: TimeInterval) -> Bool { starting < together && sinceLast >= pause }

    // MARK: - The screen

    /// How often the id is on the screen. A long command wraps, so rows are joined first.
    static func count(_ id: String, on screen: String) -> Int {
        screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined()
            .components(separatedBy: id).count - 1
    }

    static func asksSomething(_ screen: String) -> Bool {
        let end = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(3)
            .joined(separator: " ").lowercased()
        return end.contains("enter to confirm") || end.contains("enter to select") || end.contains("esc to cancel")
    }
}
