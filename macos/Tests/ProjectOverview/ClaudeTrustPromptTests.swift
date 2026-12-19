import Foundation
import Testing
@testable import Ghostty

/// The auto-answer must press ⏎ ONLY on "Yes, I trust this folder", and only for the folder the
/// conversation ran in. Screens copied from the real prompt, 2026-12-12.
struct ClaudeTrustPromptTests {
    typealias Prompt = ClaudeTrustPrompt

    static func screen(folder: String = "/Users/mahmutsalman", selected: String = "No") -> String {
        let no = selected == "No" ? "❯ No, exit" : "  No, exit"
        let yes = selected == "Yes" ? "❯ Yes, I trust this folder" : "  Yes, I trust this folder"
        return """
        ────────────────────────────────────────
         Accessing workspace:

         \(folder)

         Quick safety check: Is this a project you created or one you trust? (Like your own code, a
         well-known open source project, or work from your team). If not, take a moment to review
         what's in this folder first.

         Claude Code'll be able to read, edit, and execute files here. This is your home folder, so
         Yes lasts for this session only.

         Security guide

         \(no)
           \(yes.trimmingCharacters(in: .whitespaces))

         enter to confirm · esc to cancel
        """
    }

    @Test func readsTheFolderAndTheSelection() {
        #expect(Prompt.parse(Self.screen()) == .init(folder: "/Users/mahmutsalman", selection: .no))
        #expect(Prompt.parse(Self.screen(selected: "Yes"))?.selection == .yes)
    }

    @Test func noSelectedMeansPressDownNeverEnter() {
        #expect(Prompt.next(screen: Self.screen(selected: "No"), expectedFolder: "/Users/mahmutsalman") == .pressDown)
    }

    @Test func yesSelectedMeansEnter() {
        #expect(Prompt.next(screen: Self.screen(selected: "Yes"), expectedFolder: "/Users/mahmutsalman") == .pressEnter)
    }

    @Test func aPromptForAnotherFolderIsLeftAlone() {
        let step = Prompt.next(screen: Self.screen(folder: "/tmp/evil", selected: "Yes"),
                               expectedFolder: "/Users/mahmutsalman")
        guard case .leaveAlone = step else { Issue.record("answered a prompt for another folder"); return }
    }

    @Test func aRunningConversationIsNotAPrompt() {
        let chat = "> fix the bug\n⏺ Done. Yes, I trust this folder was mentioned in a doc.\n"
        #expect(Prompt.next(screen: chat, expectedFolder: "/Users/mahmutsalman") == .wait)
    }

    @Test func aWrappedLongPathIsJoined() {
        let wrapped = Self.screen(folder: "/Users/mahmutsalman/Documents/MyCodingProjects/\n Projects/MemoDeck")
        #expect(Prompt.parse(wrapped)?.folder == "/Users/mahmutsalman/Documents/MyCodingProjects/Projects/MemoDeck")
    }

    // MARK: - Claude Code 2.1.353: other words, same two choices (copied from the real screen, 2026-12-19)

    static func newScreen(folder: String = "/Users/mahmutsalman", selected: String = "No") -> String {
        """
        ──────────────────────────────────────────────
         Trust this folder?

         \(folder)

         This is your home folder, so Yes lasts for this session only.
         Files here can run code without asking. Learn more

         \(selected == "No" ? "❯" : " ") No, exit
         \(selected == "Yes" ? "❯" : " ") Yes, I trust this folder

         enter to confirm · esc to cancel


        """
    }

    @Test func theNewWordingIsAnsweredToo() {
        #expect(Prompt.next(screen: Self.newScreen(), expectedFolder: "/Users/mahmutsalman") == .pressDown)
        #expect(Prompt.next(screen: Self.newScreen(selected: "Yes"), expectedFolder: "/Users/mahmutsalman") == .pressEnter)
        guard case .leaveAlone = Prompt.next(screen: Self.newScreen(folder: "/tmp/evil"), expectedFolder: "/Users/mahmutsalman")
        else { Issue.record("answered for another folder"); return }
    }

    @Test func theNextWordingWillBeAnsweredToo() {
        let other = Self.newScreen().replacingOccurrences(of: "Trust this folder?", with: "Is this yours?")
        #expect(Prompt.next(screen: other, expectedFolder: "/Users/mahmutsalman") == .pressDown)
    }

    @Test func thePromptQuotedInAConversationIsLeftAlone() {
        let chat = Self.newScreen(selected: "Yes") + "\n⏺ That is the question it shows.\n\n❯ \n  auto mode on\n"
        #expect(Prompt.next(screen: chat, expectedFolder: "/Users/mahmutsalman") == .wait)
    }
}
