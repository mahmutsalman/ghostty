import Foundation
import Testing
@testable import Ghostty

/// LIVE has to mean "that `claude` is still running", not "some process has that number".
///
/// The scar, 2026-11-26: an entry written before a reboot pointed at pid 4385. macOS had handed
/// that pid to `MessagesActionExtension`, `kill(4385, 0)` said yes, the row showed LIVE, and a LIVE
/// row refuses to open — so the Jobhunt conversation could not be resumed from the window at all.
struct ClaudeSessionRegistryTests {
    typealias Entry = ClaudeSessionRegistry.Entry

    static let recorded = "2026-11-24T01:26:12"

    static var recordedAt: Date { Entry(sessionID: "s", pid: 1, updated: recorded).recordedAt! }

    static func claude(startedAfterRecord offset: TimeInterval, parent: pid_t = 500) -> ClaudeProcess {
        ClaudeProcess(
            name: "claude",
            executable: "/Users/test/.local/share/claude/versions/2.1.332",
            started: recordedAt.addingTimeInterval(offset),
            parent: parent)
    }

    static func entry(pid: Int? = 4385) -> Entry {
        Entry(sessionID: "134a8fe6", pid: pid, updated: recorded)
    }

    @Test func theHooksTimestampParses() {
        #expect(Entry(sessionID: "s", pid: 1, updated: Self.recorded).recordedAt != nil)
        #expect(Entry(sessionID: "s", pid: 1, updated: nil).recordedAt == nil)
    }

    @Test func aDeadPidIsNotLive() {
        #expect(!Self.entry().isRunning { _ in nil })
        #expect(!Self.entry(pid: nil).isRunning { _ in Self.claude(startedAfterRecord: -2) })
    }

    /// The Jobhunt case: the pid is alive, but it is Messages.
    @Test func aPidThatNowBelongsToAnotherProgramIsNotLive() {
        let messages = ClaudeProcess(
            name: "MessagesActionExtension",
            executable: "/System/Applications/Messages.app/Contents/Extensions/"
                + "MessagesActionExtension.appex/Contents/MacOS/MessagesActionExtension",
            started: Self.recordedAt.addingTimeInterval(115_000),
            parent: 1)
        #expect(!Self.entry().isRunning { _ in messages })
    }

    /// The subtler twin: the recycled pid went to ANOTHER `claude`, started after the record.
    @Test func aClaudeThatStartedAfterTheRecordIsADifferentClaude() {
        #expect(!Self.entry().isRunning { _ in Self.claude(startedAfterRecord: 3_600) })
    }

    @Test func theClaudeThatWroteTheRecordIsLive() {
        #expect(Self.entry().isRunning { _ in Self.claude(startedAfterRecord: -2) })
        // Resumed hours into its life: the hook writes again, the process is far older. Still it.
        #expect(Self.entry().isRunning { _ in Self.claude(startedAfterRecord: -40_000) })
    }

    /// `p_comm` for a real `claude` is its version number, so the name comes from argv[0] and the
    /// executable path has to be enough on its own.
    @Test func aVersionNamedBinaryStillCountsAsClaude() {
        let process = ClaudeProcess(
            name: "2.1.332",
            executable: "/Users/test/.local/share/claude/versions/2.1.332",
            started: Self.recordedAt.addingTimeInterval(-2),
            parent: 500)
        #expect(Self.entry().isRunning { _ in process })
    }

    /// claude(10) <- zsh(20) <- login(30) <- Terminal(40)
    @Test func theOwningAppIsFoundByWalkingUpTheParents() {
        let table: [pid_t: ClaudeProcess] = [
            10: Self.claude(startedAfterRecord: 0, parent: 20),
            20: ClaudeProcess(name: "zsh", executable: "/bin/zsh", started: Self.recordedAt, parent: 30),
            30: ClaudeProcess(name: "login", executable: "/usr/bin/login", started: Self.recordedAt, parent: 40),
            40: ClaudeProcess(name: "Terminal", executable: "/T", started: Self.recordedAt, parent: 1),
        ]
        let owner = ClaudeProcessProbe.owningApp(of: 10, lookup: { table[$0] }, isApp: { $0 == 40 })
        #expect(owner == 40)
        #expect(ClaudeProcessProbe.owningApp(of: 10, lookup: { table[$0] }, isApp: { _ in false }) == nil)
    }

    /// Against the real process table: this test process is alive and is not `claude`.
    /// (Not pid 1: root's arguments are unreadable, so launchd comes back with an empty name.)
    @Test func theRealProbeReadsTheRealProcessTable() throws {
        let me = try #require(ClaudeProcessProbe.lookup(getpid()))
        #expect(me.parent == getppid())
        #expect(me.started < Date())
        #expect(!me.executable.isEmpty)
        #expect(!ClaudeProcessProbe.looksLikeClaude(me))
        #expect(ClaudeProcessProbe.lookup(0) == nil)
    }
}
