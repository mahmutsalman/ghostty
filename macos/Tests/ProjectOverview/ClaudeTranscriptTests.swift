import Foundation
import Testing
@testable import Ghostty

/// Fixtures for the transcript index. Every rule tested here was measured against his real store
/// on 2026-09-07, and the three marked 🔴 are regression tests for behaviour that shipped wrong.
struct ClaudeTranscriptTests {

    // MARK: - Fixture building

    /// One record, written the way Claude Code writes them: compact, one JSON object per line.
    static func record(_ pairs: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: pairs, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    static func userRecord(text: String, at timestamp: String, cwd: String, branch: String = "main") -> String {
        record([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
            "timestamp": timestamp,
            "cwd": cwd,
            "gitBranch": branch,
        ])
    }

    static func assistantRecord(text: String, at timestamp: String) -> String {
        record([
            "type": "assistant",
            "message": ["role": "assistant", "content": [["type": "text", "text": text]]],
            "timestamp": timestamp,
        ])
    }

    static func aiTitle(_ title: String) -> String {
        record(["type": "ai-title", "aiTitle": title])
    }

    static func lastPrompt(_ prompt: String) -> String {
        record(["type": "last-prompt", "lastPrompt": prompt])
    }

    /// A store on disk, so the scanner can be pointed at fixtures instead of his real ~/.claude.
    final class Store {
        let root: URL

        init() throws {
            root = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("claude-transcripts-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func write(
            _ lines: [String],
            id: String = UUID().uuidString,
            inProject project: String = "-Users-test",
            modified: Date? = nil
        ) throws -> URL {
            let dir = root.appendingPathComponent(project)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(id).jsonl")
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            if let modified {
                try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            }
            return url
        }

        func scan() async -> [ClaudeTranscriptSummary] {
            await ClaudeTranscriptScanner(root: root).scan()
        }
    }

    /// Enough filler to push a fixture over a size threshold, as one long record rather than many.
    static func padding(bytes: Int) -> String {
        record(["type": "attachment", "pad": String(repeating: "x", count: bytes)])
    }

    // MARK: - The label

    @Test func titleComesFromTheLastAiTitleRecord() throws {
        // Claude Code re-emits `ai-title` as a conversation goes on, so the last one is current.
        // Taking the first would pin a session to whatever it was about in its opening minutes.
        let lines = [
            Self.aiTitle("Early guess at the topic"),
            Self.userRecord(text: "hello", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
            Self.aiTitle("obs-recording-scene-switch-fix"),
        ]
        let fields = ClaudeTranscriptParser.fields(
            head: Data(lines.joined(separator: "\n").utf8), tail: Data())
        #expect(fields.title == "obs-recording-scene-switch-fix")
    }

    @Test func labelFallsBackToTheLastPromptWhenThereIsNoTitle() async throws {
        let store = try Store()
        try store.write([
            Self.userRecord(text: "hello", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
            Self.lastPrompt("/loop You are the BIRDS lane"),
        ])
        let sessions = await store.scan()
        #expect(sessions.count == 1)
        #expect(sessions.first?.title == "/loop You are the BIRDS lane")
    }

    @Test func theLastThingHeSaidAndTheLastThingClaudeSaidAreBothCaptured() throws {
        let lines = [
            Self.userRecord(text: "first", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
            Self.assistantRecord(text: "an early reply", at: "2026-09-06T10:00:05.000Z"),
            Self.lastPrompt("i dont understand can i sleep now?"),
            Self.assistantRecord(text: "Stream ended cleanly.", at: "2026-09-06T22:55:56.000Z"),
        ]
        let fields = ClaudeTranscriptParser.fields(
            head: Data(lines.joined(separator: "\n").utf8), tail: Data())
        #expect(fields.lastPrompt == "i dont understand can i sleep now?")
        #expect(fields.lastAssistantText == "Stream ended cleanly.")
    }

    @Test func contentIsReadFromAPlainStringAsWellAsFromBlocks() throws {
        // `message.content` is a String in some records and an array of blocks in others.
        let line = Self.record([
            "type": "assistant",
            "message": ["role": "assistant", "content": "a bare string reply"],
            "timestamp": "2026-09-06T10:00:00.000Z",
        ])
        let fields = ClaudeTranscriptParser.fields(head: Data(line.utf8), tail: Data())
        #expect(fields.lastAssistantText == "a bare string reply")
    }

    // MARK: - Ordering

    /// 🔴 The regression test for the bug in the shipped version: it sorted by the file's
    /// modification date. In his real store 48 of 162 transcripts share an mtime with another file
    /// — nine of them on `Sep 7 02:09` — so that sort put the list in essentially arbitrary order.
    @Test func orderingUsesTheInnerTimestampNotTheFileModificationDate() async throws {
        let store = try Store()
        let older = Date(timeIntervalSince1970: 1_000_000)
        let newer = Date(timeIntervalSince1970: 2_000_000)

        // The conversation that ended EARLIER is given the LATER mtime.
        try store.write([
            Self.aiTitle("ended at noon"),
            Self.userRecord(text: "a", at: "2026-09-06T12:00:00.000Z", cwd: "/Users/test"),
        ], modified: newer)
        try store.write([
            Self.aiTitle("ended at midnight"),
            Self.userRecord(text: "b", at: "2026-09-06T23:59:00.000Z", cwd: "/Users/test"),
        ], modified: older)

        let sessions = await store.scan()
        #expect(sessions.map(\.title) == ["ended at midnight", "ended at noon"])
    }

    @Test func timestampsParseWithAndWithoutFractionalSeconds() throws {
        let withFraction = ClaudeTranscriptParser.date(fromISO8601: "2026-09-07T07:22:20.941Z")
        let plain = ClaudeTranscriptParser.date(fromISO8601: "2026-09-07T07:22:20Z")
        #expect(withFraction == plain)          // sub-second precision is deliberately dropped
        #expect(withFraction != nil)
        #expect(ClaudeTranscriptParser.date(fromISO8601: "not a date") == nil)
        #expect(ClaudeTranscriptParser.date(fromISO8601: "") == nil)
    }

    // MARK: - The two filters

    /// 🔴 The subagent fixture deliberately carries a `last-prompt` AND an assistant reply, because
    /// the real ones do. That is why the directory prefix has to be the filter: no floor based on
    /// what a transcript contains will ever drop them.
    @Test func subagentTranscriptsAreExcludedByTheirDirectoryNotTheirContent() async throws {
        let store = try Store()
        try store.write([
            Self.lastPrompt("reply with exactly: OK"),
            Self.assistantRecord(text: "OK", at: "2026-09-07T07:52:10.000Z"),
        ], inProject: "-private-tmp-claude-501--Users-test-scratchpad")
        try store.write([
            Self.aiTitle("a real conversation"),
            Self.userRecord(text: "hello", at: "2026-09-07T08:00:00.000Z", cwd: "/Users/test"),
        ])

        let sessions = await store.scan()
        #expect(sessions.map(\.title) == ["a real conversation"])
    }

    @Test func aTranscriptWithNothingToShowIsExcluded() async throws {
        let store = try Store()
        // No title, no last-prompt, nothing said: a session opened and abandoned. Listing it as
        // "Session 419cc760" is worse than leaving it out.
        try store.write([
            Self.record(["type": "mode", "mode": "normal"]),
            Self.userRecord(
                text: "<local-command-caveat>injected</local-command-caveat>",
                at: "2026-09-01T10:00:00.000Z",
                cwd: "/Users/test"),
            Self.padding(bytes: 8_000),
        ], inProject: "-Users-junk")
        // Paired with a good transcript on purpose: `isEmpty` alone would also pass if the scanner
        // were returning nothing at all, which is not what this test is about.
        try store.write([
            Self.aiTitle("a real conversation"),
            Self.userRecord(text: "hi", at: "2026-09-01T11:00:00.000Z", cwd: "/Users/test"),
        ], inProject: "-Users-real")

        let sessions = await store.scan()
        #expect(sessions.map(\.title) == ["a real conversation"])
    }

    @Test func nonTranscriptFilesAndNestedDirectoriesAreIgnored() async throws {
        let store = try Store()
        let dir = store.root.appendingPathComponent("-Users-test")
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("memory"), withIntermediateDirectories: true)
        try "not a transcript".write(
            to: dir.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        try store.write([Self.aiTitle("t"), Self.padding(bytes: 8_000)], id: "not-a-uuid")
        try store.write([
            Self.aiTitle("the only real one"),
            Self.userRecord(text: "hi", at: "2026-09-07T08:00:00.000Z", cwd: "/Users/test"),
        ])

        let sessions = await store.scan()
        #expect(sessions.map(\.title) == ["the only real one"])
    }

    // MARK: - Where a resume has to run

    /// 🔴 A session can `cd` mid-conversation while its transcript stays in the directory it was
    /// started in. `obs-recording-scene-switch-fix` is the real case: its first record says
    /// `~/Library/Application Support/obs-studio/logs`, but it lives under `-Users-mahmutsalman`
    /// and must resume from `~`. Taking the first `cwd` would send it to the wrong place.
    @Test func resumeDirectoryIsTheCwdThatMatchesTheTranscriptDirectory() throws {
        let cwds = ["/Users/mahmutsalman/Library/Application Support/obs-studio/logs",
                    "/Users/mahmutsalman"]
        #expect(ClaudeTranscriptParser.resumeDirectory(
            from: cwds, transcriptDirectoryName: "-Users-mahmutsalman") == "/Users/mahmutsalman")
        // Nothing matches: better no directory than a guessed one — the new tab inherits its default.
        #expect(ClaudeTranscriptParser.resumeDirectory(
            from: cwds, transcriptDirectoryName: "-Users-someone-else") == nil)
    }

    /// 🔴 A session whose first message carried pasted images pushes its launch directory past the
    /// head window, and one that `cd`s deeper never records it again. Walking up from a path it did
    /// record recovers 25 of the 28 transcripts where nothing matches directly.
    @Test func theLaunchDirectoryIsRecoveredByWalkingUpFromADeeperCwd() throws {
        // Everything this session recorded is below where it started.
        let cwds = ["/Users/mahmutsalman/Documents/MyCodingProjects/Projects/EfficiencApps3/ghostty"]
        #expect(ClaudeTranscriptParser.resumeDirectory(
            from: cwds, transcriptDirectoryName: "-Users-mahmutsalman") == "/Users/mahmutsalman")
        #expect(ClaudeTranscriptParser.resumeDirectory(
            from: cwds,
            transcriptDirectoryName: "-Users-mahmutsalman-Documents-MyCodingProjects-Projects")
            == "/Users/mahmutsalman/Documents/MyCodingProjects/Projects")
        // An unrelated directory is still not guessed at.
        #expect(ClaudeTranscriptParser.resumeDirectory(
            from: cwds, transcriptDirectoryName: "-Users-someone-else") == nil)
        #expect(ClaudeTranscriptParser.resumeDirectory(
            from: [], transcriptDirectoryName: "-Users-mahmutsalman") == nil)
    }

    @Test func theFlattenedDirectoryNameIsOnlyEverComputedForwards() throws {
        // `/`, `.` and `_` all become `-`, which is why this mapping must never be inverted:
        // `-Users-x-blender-parallel-test-job-02` could be any of several real paths.
        #expect(RecentClaudeSessions.transcriptDirectory(forPath: "/Users/test").lastPathComponent
            == "-Users-test")
        #expect(RecentClaudeSessions.transcriptDirectory(forPath: "/a/b.c/d_e").lastPathComponent
            == "-a-b-c-d-e")
        #expect(RecentClaudeSessions.transcriptDirectory(
            forPath: "/private/tmp/claude-501/-Users-x/scratchpad").lastPathComponent
            == "-private-tmp-claude-501--Users-x-scratchpad")
    }

    // MARK: - Reading only the ends of a large file

    /// 🔴 A transcript whose only `ai-title` sits in the middle must still be titled. Four real
    /// transcripts are that shape, and a naive "head plus tail" read leaves a hole between the two
    /// windows that swallows exactly this record.
    @Test func aTitleInTheMiddleOfAMediumSizedTranscriptIsStillFound() async throws {
        let store = try Store()
        try store.write([
            Self.userRecord(text: "start", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
            Self.padding(bytes: 120_000),
            Self.aiTitle("buried in the middle"),
            Self.padding(bytes: 120_000),
            Self.assistantRecord(text: "done", at: "2026-09-06T11:00:00.000Z"),
        ])
        let sessions = await store.scan()
        #expect(sessions.first?.title == "buried in the middle")
    }

    /// 🔴 Above the whole-file threshold both boundary lines are fragments. They must be discarded,
    /// never glued together: a fragment of one record followed by a fragment of another can still
    /// contain a byte sequence that scans as a `"timestamp"`, which dates the session wrong instead
    /// of failing loudly.
    @Test func theFragmentedBoundaryLinesOfAWindowedReadAreDiscarded() async throws {
        let store = try Store()
        let big = ClaudeTranscriptParser.headBytes + ClaudeTranscriptParser.tailBytes
        let url = try store.write([
            Self.aiTitle("a long conversation"),
            Self.userRecord(text: "start", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
            Self.padding(bytes: big),                       // straddles both window boundaries
            Self.lastPrompt("the last thing he typed"),
            Self.assistantRecord(text: "the last reply", at: "2026-09-06T23:00:00.000Z"),
        ])
        let size = Int64((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
        #expect(size > Int64(big))                          // the windowed path, not the whole-file one

        let (head, tail) = try #require(ClaudeTranscriptScanner.read(url, size: size))
        #expect(tail.first == UInt8(ascii: "{"))            // the tail begins at a record, not mid-line

        let fields = ClaudeTranscriptParser.fields(head: head, tail: tail)
        #expect(fields.title == "a long conversation")      // from the head
        #expect(fields.lastPrompt == "the last thing he typed")
        #expect(fields.lastAssistantText == "the last reply")
        #expect(fields.lastTimestamp == ClaudeTranscriptParser.date(fromISO8601: "2026-09-06T23:00:00.000Z"))
    }

    @Test func anEnormousLineIsSkippedWithoutLosingTheRecordsAfterIt() throws {
        // Pasted images arrive as one multi-megabyte line. Decoding it would be pure waste, and the
        // records after it still matter.
        let lines = [
            Self.padding(bytes: 600_000),
            Self.aiTitle("still found"),
        ]
        let fields = ClaudeTranscriptParser.fields(
            head: Data(lines.joined(separator: "\n").utf8), tail: Data())
        #expect(fields.title == "still found")
    }

    // MARK: - Enrichment

    @Test func costIsReadWhenPresentAndAbsentOtherwise() async throws {
        let store = try Store()
        try store.write([
            Self.aiTitle("with cost"),
            Self.userRecord(text: "hi", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
            // `totalDuration` counts idle time across resumes — values like 2861 minutes — so it is
            // read by nothing and shown nowhere.
            Self.record(["type": "cost-state", "totalCostUSD": 12.92, "totalDuration": 171_660_000]),
        ], inProject: "-Users-a")
        try store.write([
            Self.aiTitle("without cost"),
            Self.userRecord(text: "hi", at: "2026-09-05T10:00:00.000Z", cwd: "/Users/test"),
        ], inProject: "-Users-b")

        let sessions = await store.scan()
        #expect(sessions.first(where: { $0.title == "with cost" })?.costUSD == 12.92)
        #expect(sessions.first(where: { $0.title == "without cost" })?.costUSD == nil)
    }

    /// The cache keys on `(size, mtime)` so a refresh that changed nothing does not re-read 1.7GB.
    /// Whether a read happened is not observable from out here — what is observable, and what would
    /// actually hurt, is a cache that goes stale. So this asserts the invalidation, twice: an
    /// unchanged store gives the identical answer, and a rewritten transcript gives a new one.
    @Test func theCacheIsStableAndStillNoticesAChangedTranscript() async throws {
        let store = try Store()
        let id = UUID().uuidString
        try store.write([
            Self.aiTitle("before"),
            Self.userRecord(text: "hi", at: "2026-09-06T10:00:00.000Z", cwd: "/Users/test"),
        ], id: id)

        let scanner = ClaudeTranscriptScanner(root: store.root)
        let first = await scanner.scan()
        #expect(first.map(\.title) == ["before"])
        #expect(await scanner.scan() == first)

        try store.write([
            Self.aiTitle("after"),
            Self.userRecord(text: "hi again", at: "2026-09-06T12:00:00.000Z", cwd: "/Users/test"),
        ], id: id)
        #expect(await scanner.scan().map(\.title) == ["after"])
    }
}
