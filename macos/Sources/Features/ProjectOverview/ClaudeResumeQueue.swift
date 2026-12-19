import AppKit

/// Custom fork: brings conversations back one after the other (his ask 2026-12-19: one loop opens the tabs, one types the
/// resume command, one answers Yes, with half a second between them).
///
/// Every way of resuming goes through here. Before, each tab started its `claude` the moment it opened: 13 at once, and the
/// five that stopped at a question stayed there for eight minutes with nothing to say so. Rules: `ClaudeResumeSteps`.
@MainActor
final class ClaudeResumeQueue {
    static let shared = ClaudeResumeQueue()

    private struct Job {
        weak var window: TerminalWindow?
        let id: String
        let command: String
        let folder: String?
        var phase = ClaudeResumeSteps.Phase.queued
        var since = Date()
        var tries = 0
        var shownBefore = 0
        var asks = false
    }

    private var jobs: [Job] = []
    private var timer: Timer?
    private var lastStart = Date.distantPast
    /// This round, for "7/13" on the ↺ button.
    private var total = 0, finished = 0, began = Date()

    /// Conversations on their way: they must not be offered, or resumed, a second time.
    var pending: Set<String> { Set(jobs.filter { $0.phase != .failed }.map(\.id)) }

    var progress: String? {
        jobs.contains { [.queued, .typed, .started].contains($0.phase) } && total > 1 ? "\(finished)/\(total)" : nil
    }

    func phase(of window: TerminalWindow) -> ClaudeResumeSteps.Phase? { jobs.first { $0.window === window }?.phase }

    /// The conversation on its way into this tab.
    func conversation(for window: TerminalWindow) -> String? { jobs.first { $0.window === window }?.id }

    func window(bringing id: String) -> TerminalWindow? { jobs.first { $0.id == id && $0.phase != .failed }?.window }

    func add(_ window: TerminalWindow, id: String, command: String, folder: String?) {
        jobs.removeAll { $0.window === window || $0.window == nil }
        if progress == nil && !jobs.contains(where: { $0.phase == .queued }) { total = 0; finished = 0; began = Date() }
        total += 1
        jobs.append(Job(window: window, id: id, command: command, folder: folder))
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { ClaudeResumeQueue.shared.tick() }
        }
    }

    private func surface(of window: TerminalWindow) -> Ghostty.SurfaceView? {
        guard let controller = window.windowController as? BaseTerminalController else { return nil }
        return controller.focusedSurface ?? Array(controller.surfaceTree).first
    }

    private func tick() {
        var changed = false
        // The tab he is looking at first, then in order.
        let order = jobs.indices.sorted { a, b in
            let fa = jobs[a].window?.isKeyWindow == true, fb = jobs[b].window?.isKeyWindow == true
            return fa != fb ? fa : a < b
        }
        var gone = Set<Int>()
        for i in order {
            let job = jobs[i]
            guard let window = job.window, let view = surface(of: window), let model = view.surfaceModel else {
                gone.insert(i); changed = true; continue                       // he closed the tab
            }
            if job.phase == .failed {                                          // the mark stays until he has seen it
                if window.isKeyWindow, Date().timeIntervalSince(job.since) > 10 { gone.insert(i); changed = true }
                continue
            }
            var look = ClaudeResumeSteps.Look()
            look.running = ClaudeSessionRegistry.shared.hasRunningClaude(in: window)
            look.inPhase = Date().timeIntervalSince(job.since)
            look.tries = job.tries
            let starting = jobs.filter { $0.phase == .typed || ($0.phase == .started && !$0.asks) }.count
            if !look.running {
                if job.phase == .queued, !ClaudeResumeSteps.mayStart(
                    starting: starting, sinceLast: Date().timeIntervalSince(lastStart)) { continue }
                look.shellIdle = ClaudeTabSnapshot.isIdleShell(window)
                look.atPrompt = !view.needsConfirmQuit
                if job.phase == .typed || job.phase == .started {
                    let screen = view.cachedVisibleContents.get()
                    look.commandShown = ClaudeResumeSteps.count(job.id, on: screen) > job.shownBefore
                    look.asksSomething = ClaudeResumeSteps.asksSomething(screen)
                    jobs[i].asks = look.asksSomething
                }
            }

            let action = ClaudeResumeSteps.next(job.phase, look)
            let name = String(job.id.prefix(8))
            switch action {
            case .wait:
                continue
            case .type:
                jobs[i].shownBefore = ClaudeResumeSteps.count(job.id, on: view.cachedVisibleContents.get())
                // ⌃U first: whatever he, or an earlier try, left on the line is not part of the command.
                model.sendKeyEvent(.init(key: .u, text: "u", mods: .ctrl, unshiftedCodepoint: 117))
                model.sendKeyEvent(.init(key: .u, action: .release, mods: .ctrl, unshiftedCodepoint: 117))
                model.sendText(job.command)
                jobs[i].tries += 1
                lastStart = Date()
                move(i, to: .typed)
            case .pressEnter:
                model.sendKeyEvent(.init(key: .enter, action: .press))
                model.sendKeyEvent(.init(key: .enter, action: .release))
                ClaudeTrustAutoAnswer.watch(window, folder: job.folder, label: name)
                move(i, to: .started)
            case .done:
                finished += 1
                gone.insert(i)
                trace("\(name): running after \(elapsed)")
            case .askHim:
                trace("\(name): ❗ waiting for you after \(elapsed). On its screen: \(Self.ending(view.cachedVisibleContents.get()))")
                move(i, to: .needsYou)
            case .giveUp:
                trace("\(name): ❗ back at the prompt, no conversation. On its screen: \(Self.ending(view.cachedVisibleContents.get()))")
                move(i, to: .failed)
            }
            changed = true
        }
        if !gone.isEmpty { jobs = jobs.enumerated().filter { !gone.contains($0.offset) }.map(\.element) }
        if jobs.isEmpty {
            timer?.invalidate()
            timer = nil
            trace("finished: \(finished) of \(total) running after \(elapsed)")
        }
        if changed { TabSidebar.setNeedsRefresh() }
    }

    private func move(_ i: Int, to phase: ClaudeResumeSteps.Phase) {
        jobs[i].phase = phase
        jobs[i].since = Date()
    }

    private var elapsed: String { String(format: "%.1f s", Date().timeIntervalSince(began)) }
    private func trace(_ line: String) { ClaudeTabSnapshot.shared.trace("  resume: " + line) }

    /// The last rows of the screen, for the log: next time Claude Code changes a question, the new words are there.
    private static func ending(_ screen: String) -> String {
        screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { row in row.contains { $0.isLetter || $0.isNumber } }.suffix(8)
            .map { String($0.prefix(90)) }.joined(separator: " ⏎ ")
    }
}
