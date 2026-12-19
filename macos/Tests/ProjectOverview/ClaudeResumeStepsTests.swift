import Foundation
import Testing
@testable import Ghostty

struct ClaudeResumeStepsTests {
    typealias S = ClaudeResumeSteps
    static func look(_ change: (inout S.Look) -> Void) -> S.Look { var l = S.Look(); change(&l); return l }

    @Test func typesOnlyAtAPlainPrompt() {
        #expect(S.next(.queued, Self.look { $0.atPrompt = true }) == .type)
        #expect(S.next(.queued, Self.look { _ in }) == .wait)                       // the shell is still starting
        #expect(S.next(.queued, Self.look { $0.inPhase = 5 }) == .type)             // a shell that never says it is ready
        #expect(S.next(.queued, Self.look { $0.atPrompt = true; $0.shellIdle = false; $0.inPhase = 99 }) == .wait)
    }

    @Test func enterOnlyOnceTheCommandIsShown() {
        #expect(S.next(.typed, Self.look { $0.tries = 1 }) == .wait)
        #expect(S.next(.typed, Self.look { $0.tries = 1; $0.commandShown = true }) == .pressEnter)
        #expect(S.next(.typed, Self.look { $0.tries = 1; $0.inPhase = 4 }) == .type)
        #expect(S.next(.typed, Self.look { $0.tries = 3; $0.inPhase = 4 }) == .giveUp)
        #expect(S.next(.typed, Self.look { $0.tries = 1; $0.inPhase = 4; $0.shellIdle = false }) == .giveUp)
    }

    @Test func aStuckTabIsSaidNotHidden() {
        let up = Self.look { $0.shellIdle = false; $0.inPhase = 9 }
        #expect(S.next(.started, up) == .wait)                                      // a big conversation is slow
        #expect(S.next(.started, Self.look { $0.shellIdle = false; $0.inPhase = 9; $0.asksSomething = true }) == .askHim)
        #expect(S.next(.started, Self.look { $0.shellIdle = false; $0.inPhase = 31 }) == .askHim)
        #expect(S.next(.started, Self.look { $0.inPhase = 4 }) == .giveUp)          // back at the prompt
    }

    @Test func runningEndsIt() {
        for phase in [S.Phase.queued, .typed, .started, .needsYou, .failed] {
            #expect(S.next(phase, Self.look { $0.running = true }) == .done)
        }
    }

    @Test func fourAtOnceHalfASecondApart() {
        #expect(S.mayStart(starting: 3, sinceLast: 0.5))
        #expect(!S.mayStart(starting: 4, sinceLast: 9))
        #expect(!S.mayStart(starting: 0, sinceLast: 0.3))
    }

    @Test func findsAWrappedCommand() {
        let id = "39cdee81-c0e4-4827-afb3-32626157b7c1"
        #expect(S.count(id, on: "~ % claude --resume 39cdee81-c0e4-48\n27-afb3-32626157b7c1") == 1)
        #expect(S.count(id, on: "~ % claude") == 0)
    }

    @Test func aConversationIsNotAQuestion() {
        #expect(S.asksSomething(" ❯ No\n   Yes\n\n enter to confirm · esc to cancel\n"))
        #expect(!S.asksSomething("press enter to confirm\nok\nok\n❯ \n  auto mode on · 32 agents"))
    }
}
