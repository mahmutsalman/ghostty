import Foundation
import OSLog

/// Custom fork (Slice 8): every Claude Code conversation still on disk, newest first.
///
/// ## Why this exists when `ClaudeSessionRegistry` already does
///
/// The registry answers "what ran in THIS tab" — and it can only answer it for sessions it watched
/// live, from the moment its hook was installed. Nothing before that exists to it. The store on
/// disk, on the other hand, holds everything Claude Code has kept: measured 2026-09-07, 157
/// conversations over 31 days that the registry knew nothing about.
///
/// ADR-0005 rejected reading this store, and was right to: as a way to *guess which tab owned a
/// conversation* it cannot tell nine concurrent sessions apart and would pick a wrong one silently.
/// This is the other use of the same data — a list he reads and picks from himself. There is no
/// guess in it, so none of that risk applies. See ADR-0006.
///
/// ## What makes it cheap
///
/// The store is 1.7GB. Reading it whole would be absurd, and unnecessary: every field worth showing
/// lives either in the first records of a transcript or in its last ones, because Claude Code
/// re-emits its title and last prompt as the conversation grows. Reading 64KB from the front and
/// 256KB from the back indexed all 157 sessions in **215ms**.
///
/// 🔴 **Order by the timestamps inside the transcript, never by the file's mtime.** In his real
/// store dozens of transcripts share an identical mtime (`Sep 7 02:09`) from some bulk touch, which
/// is what made the first version of this list look arbitrary.
struct ClaudeTranscriptSummary: Identifiable, Equatable, Sendable {
    /// The Claude Code session id — the thing `claude --resume` takes.
    let id: String

    /// The conversation's own name for itself, from its `ai-title` records. This is the whole
    /// reason the window is readable; the alternative (his opening sentence) produced labels like
    /// `we have ghosty kinesin app.[Image #1] [Imag…`.
    let title: String

    /// The last thing he typed, and the last thing Claude said — enough to recognise a
    /// conversation without opening it.
    let lastPrompt: String?
    let lastAssistantText: String?

    /// The directory `claude --resume` must run from for this id to resolve.
    ///
    /// 🔴 Not simply the first `cwd` in the file. A session can `cd` mid-conversation, and its
    /// transcript stays in the directory it was *started* in — `obs-recording-scene-switch-fix`
    /// records `~/Library/Application Support/obs-studio/logs` while living under
    /// `-Users-mahmutsalman`. The authority is which `cwd` flattens to the containing directory
    /// name. Verified against the real store: 146 of 157 transcripts have one, 0 disagree.
    let resumeDirectory: String?

    let gitBranch: String?
    let firstActivity: Date
    let lastActivity: Date
    let byteSize: Int64

    /// Only ~a quarter of transcripts carry a `cost-state` record, so this is a badge when present
    /// and nothing when absent — never a column that has to be filled.
    let costUSD: Double?
}

// MARK: - Parsing

/// The pure half: everything that turns bytes into a `ClaudeTranscriptSummary`, with no I/O policy
/// and no state, so it can be tested against fixtures.
enum ClaudeTranscriptParser {
    /// How much to read from each end of a transcript.
    ///
    /// The head has to reach the first `user` record (the session's start time and its `cwd`); the
    /// tail has to reach back past the last assistant turn, which can be long. Both are generous
    /// on purpose — the cost is bounded and a missing field is a row that reads wrong.
    static let headBytes = 64 * 1024
    static let tailBytes = 256 * 1024

    /// Lines above this are inline image data, not one of the small records we decode.
    private static let maxRecordBytes = 512 * 1024

    private static let aiTitleMarker = Data(#""type":"ai-title""#.utf8)
    private static let lastPromptMarker = Data(#""type":"last-prompt""#.utf8)
    private static let assistantMarker = Data(#""type":"assistant""#.utf8)
    private static let costStateMarker = Data(#""type":"cost-state""#.utf8)
    private static let timestampKey = Data(#""timestamp":""#.utf8)
    private static let cwdKey = Data(#""cwd":""#.utf8)
    private static let gitBranchKey = Data(#""gitBranch":""#.utf8)

    /// What one transcript yields. `title` is optional here: supplying the fallback needs another
    /// read of the file, which is the index's decision to make, not the parser's.
    struct Fields: Equatable, Sendable {
        var title: String?
        var lastPrompt: String?
        var lastAssistantText: String?
        var firstTimestamp: Date?
        var lastTimestamp: Date?
        var cwds: [String] = []
        var gitBranch: String?
        var costUSD: Double?
    }

    /// Extract everything from the two chunks. `head` is scanned before `tail` so that "the last
    /// one wins" falls out of the iteration order — which is what we want, because Claude Code
    /// rewrites its title and last prompt as the conversation goes on.
    static func fields(head: Data, tail: Data) -> Fields {
        var fields = Fields()
        for chunk in [head, tail] {
            for line in chunk.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
                absorb(line: line, into: &fields)
            }
        }
        return fields
    }

    private static func absorb(line: Data, into fields: inout Fields) {
        // Timestamps first: they are on the big records too, and reading them costs one byte scan.
        if let stamp = stringValue(of: timestampKey, in: line), let date = date(fromISO8601: stamp) {
            if fields.firstTimestamp == nil { fields.firstTimestamp = date }
            fields.lastTimestamp = date
        }
        if let cwd = stringValue(of: cwdKey, in: line), !fields.cwds.contains(cwd) {
            fields.cwds.append(cwd)
        }
        if let branch = stringValue(of: gitBranchKey, in: line) {
            fields.gitBranch = branch
        }

        guard line.count <= maxRecordBytes else { return }

        if line.range(of: aiTitleMarker) != nil {
            if let title = object(line)?["aiTitle"] as? String, !title.isEmpty {
                fields.title = title
            }
        } else if line.range(of: lastPromptMarker) != nil {
            if let prompt = object(line)?["lastPrompt"] as? String, !prompt.isEmpty {
                fields.lastPrompt = prompt
            }
        } else if line.range(of: costStateMarker) != nil {
            if let cost = object(line)?["totalCostUSD"] as? Double {
                fields.costUSD = cost
            }
        } else if line.range(of: assistantMarker) != nil {
            if let message = object(line)?["message"] as? [String: Any],
               let text = lastText(of: message["content"]) {
                fields.lastAssistantText = text
            }
        }
    }

    private static func object(_ line: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
    }

    /// The last non-empty text block of an assistant turn — its closing words, which is the part
    /// that says what actually happened.
    private static func lastText(of content: Any?) -> String? {
        if let string = content as? String {
            return string.isEmpty ? nil : string
        }
        guard let blocks = content as? [[String: Any]] else { return nil }
        for block in blocks.reversed() {
            guard block["type"] as? String == "text",
                  let text = block["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            return text
        }
        return nil
    }

    /// Reads `"<key>":"<value>"` with a byte scan instead of a JSON decode, because these keys also
    /// appear on records that carry megabytes of base64 image data.
    ///
    /// Deliberately does not handle escapes: it is only used for timestamps and filesystem paths.
    static func stringValue(of key: Data, in line: Data) -> String? {
        guard let keyRange = line.range(of: key),
              let closing = line[keyRange.upperBound...].firstIndex(of: UInt8(ascii: "\""))
        else { return nil }
        let value = line[keyRange.upperBound..<closing]
        guard !value.isEmpty else { return nil }
        return String(data: Data(value), encoding: .utf8)
    }

    /// Claude Code writes `2026-09-07T07:22:20.941Z` — always UTC, always this shape.
    ///
    /// Hand-rolled because `ISO8601DateFormatter` is not `Sendable` (so it cannot be a shared
    /// static under Swift 6) and this runs on every record of every transcript. Fractional seconds
    /// are dropped: nothing here is ordered at sub-second resolution.
    static func date(fromISO8601 string: String) -> Date? {
        let bytes = Array(string.utf8)
        guard bytes.count >= 19, bytes[4] == UInt8(ascii: "-"), bytes[10] == UInt8(ascii: "T") else {
            return nil
        }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let digit = Int(bytes[index]) - 48
                guard (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        var components = DateComponents()
        components.year = number(0..<4)
        components.month = number(5..<7)
        components.day = number(8..<10)
        components.hour = number(11..<13)
        components.minute = number(14..<16)
        components.second = number(17..<19)
        return utcCalendar.date(from: components)
    }

    /// `Calendar` is a value type, so unlike the date formatters it is safe to share.
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// Which of a transcript's recorded working directories is the one `claude --resume` needs.
    ///
    /// Claude Code names a transcript's directory after the flattened path the session was
    /// *launched* from, so the answer is whichever recorded `cwd` flattens to that same name — see
    /// `ClaudeTranscriptSummary.resumeDirectory` for why it is not just `cwds.first`.
    ///
    /// 🔴 The fallback matters more than it looks. A session that opened with pasted images pushes
    /// its first `user` record — the one carrying the launch directory — past the head window
    /// entirely, and a session that `cd`s deeper never records the launch directory again. Measured
    /// on his store: 28 of 157 transcripts have no `cwd` that matches directly, and walking up from
    /// a recorded path recovers 25 of them, because a session that moved deeper still records paths
    /// *under* where it started. The last 3 contain no `cwd` at all and are genuinely unknowable.
    static func resumeDirectory(from cwds: [String], transcriptDirectoryName: String) -> String? {
        for cwd in cwds
        where RecentClaudeSessions.flattenedDirectoryName(forPath: cwd) == transcriptDirectoryName {
            return cwd
        }

        for cwd in cwds {
            var path = cwd
            while true {
                let parent = (path as NSString).deletingLastPathComponent
                guard !parent.isEmpty, parent != path else { break }
                path = parent
                if RecentClaudeSessions.flattenedDirectoryName(forPath: path)
                    == transcriptDirectoryName {
                    return path
                }
            }
        }
        return nil
    }
}

// MARK: - Scanning

/// Walks the store and caches what it finds. An actor because the scan is real I/O that must not
/// run on the main thread, and the cache is the only mutable state involved.
actor ClaudeTranscriptScanner {
    /// 🔴 **There is deliberately no minimum file size.** The shipped version had one (2KB), and it
    /// is the wrong tool twice over: measured against his real store, a floor low enough to matter
    /// catches nothing (the one junk transcript is 2 098 bytes) while a floor high enough to catch
    /// it silently ate **three real, titled conversations** of 839, 1 653 and 1 656 bytes — short
    /// sessions are still sessions. Size does not say whether a transcript has anything in it;
    /// `hasSomethingToShow` does. And the subagent transcripts are 66KB each, so no floor was ever
    /// going to catch those either — that is what `subagentDirectoryPrefix` is for.
    ///
    /// Two filters, each named for the one thing it catches, and neither of them a byte count.

    /// 🔴 Subagent transcripts must not appear in this list. A subagent writes a full transcript of
    /// its own, in a scratchpad directory, with no `ai-title` — five of them showed up in one day's
    /// worth of work as unnamed near-duplicates of each other.
    static let subagentDirectoryPrefix = "-private-tmp-claude-"

    private struct CacheEntry {
        let size: Int64
        let modified: Date
        let summary: ClaudeTranscriptSummary
    }

    private var cache: [URL: CacheEntry] = [:]

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ClaudeTranscriptScanner.self))

    /// Where Claude Code keeps its transcripts.
    static var storeURL: URL {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
    }

    /// The directory being indexed. Injectable so the tests can build a store out of fixtures —
    /// without this every rule below (ordering, both filters, the label chain) would only ever be
    /// exercised against his own live store, where a fixture cannot be planted.
    private let root: URL

    init(root: URL = ClaudeTranscriptScanner.storeURL) {
        self.root = root
    }

    /// Every conversation in the store, newest activity first.
    func scan() -> [ClaudeTranscriptSummary] {
        let fileManager = FileManager.default
        guard let projectDirs = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])
        else {
            // No store at all is normal on a machine that has never run Claude Code.
            Self.logger.debug("no transcript store at \(self.root.path, privacy: .public)")
            return []
        }

        var summaries: [ClaudeTranscriptSummary] = []
        var seen: Set<URL> = []

        for dir in projectDirs {
            let name = dir.lastPathComponent
            guard !name.hasPrefix(Self.subagentDirectoryPrefix) else { continue }
            guard let transcripts = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles])
            else { continue }

            for url in transcripts {
                guard let summary = summarize(url, transcriptDirectoryName: name) else { continue }
                seen.insert(url)
                summaries.append(summary)
            }
        }

        // Drop anything the store no longer has, so a long-running app does not accumulate the
        // memory of every transcript ever seen. (Nothing here ever deletes a file — ADR-0004.)
        cache = cache.filter { seen.contains($0.key) }

        return summaries.sorted { $0.lastActivity > $1.lastActivity }
    }

    /// One transcript, from cache when its bytes have not moved.
    private func summarize(_ url: URL, transcriptDirectoryName: String) -> ClaudeTranscriptSummary? {
        guard url.pathExtension == "jsonl" else { return nil }
        let id = url.deletingPathExtension().lastPathComponent
        guard UUID(uuidString: id) != nil else { return nil }

        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate,
              let size = values.fileSize.map(Int64.init),
              size > 0
        else { return nil }

        if let cached = cache[url], cached.size == size, cached.modified == modified {
            return cached.summary
        }

        guard let (head, tail) = Self.read(url, size: size) else { return nil }
        var fields = ClaudeTranscriptParser.fields(head: head, tail: tail)

        // The only expensive fallback, and it runs for the handful of transcripts Claude Code never
        // titled — 3 of 157 in his store.
        if fields.title == nil, fields.lastPrompt == nil {
            fields.title = RecentClaudeSessions.firstHumanSentence(in: url)
        }

        // The semantic floor. A transcript with no title, no prompt and nothing said is a session
        // that was opened and abandoned; listing it as "Session 419cc760" is worse than omitting it.
        let hasSomethingToShow = fields.title != nil
            || fields.lastPrompt != nil
            || fields.lastAssistantText != nil
        guard hasSomethingToShow else { return nil }

        let fallbackDate = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        let last = fields.lastTimestamp ?? fields.firstTimestamp ?? fallbackDate ?? modified
        let first = fields.firstTimestamp ?? fallbackDate ?? last

        let summary = ClaudeTranscriptSummary(
            id: id,
            title: fields.title
                ?? fields.lastPrompt
                ?? "Session \(id.prefix(8))",
            lastPrompt: fields.lastPrompt,
            lastAssistantText: fields.lastAssistantText,
            resumeDirectory: ClaudeTranscriptParser.resumeDirectory(
                from: fields.cwds, transcriptDirectoryName: transcriptDirectoryName),
            gitBranch: fields.gitBranch,
            firstActivity: first,
            lastActivity: last,
            byteSize: size,
            costUSD: fields.costUSD)

        cache[url] = CacheEntry(size: size, modified: modified, summary: summary)
        return summary
    }

    /// The first `headBytes` and the last `tailBytes` of a file.
    ///
    /// 🔴 Read the file **whole** when it is small enough that the two windows would meet. Reading
    /// two windows out of a 300KB file leaves a gap in the middle, and a transcript whose only
    /// `ai-title` record sits in that gap comes out untitled — 4 real transcripts in his store are
    /// exactly that shape. It also removes the seam entirely: no line is half in one window and
    /// half in the other.
    ///
    /// 🔴 For a genuinely large file, both boundary lines are dropped: the tail starts mid-line and
    /// the head ends mid-line. Neither may be handed to `JSONSerialization`, and the two halves
    /// must never be glued back together — a fragment of one record plus a fragment of another can
    /// still contain a byte sequence that scans as a `"timestamp"`, which would date the session
    /// wrong rather than fail loudly.
    static func read(_ url: URL, size: Int64) -> (head: Data, tail: Data)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let windowed = Int64(ClaudeTranscriptParser.headBytes + ClaudeTranscriptParser.tailBytes)
        guard size > windowed else {
            return ((try? handle.readToEnd()) ?? Data(), Data())
        }

        let head = (try? handle.read(upToCount: ClaudeTranscriptParser.headBytes)) ?? Data()
        let offset = UInt64(size) - UInt64(ClaudeTranscriptParser.tailBytes)
        guard (try? handle.seek(toOffset: offset)) != nil,
              var tail = try? handle.readToEnd(),
              let firstNewline = tail.firstIndex(of: UInt8(ascii: "\n"))
        else { return (head, Data()) }

        tail = Data(tail[tail.index(after: firstNewline)...])
        return (head, tail)
    }
}

// MARK: - The published index

/// The main-thread face of the scanner: what the window binds to.
@MainActor
final class ClaudeTranscriptIndex: ObservableObject {
    static let shared = ClaudeTranscriptIndex()

    @Published private(set) var sessions: [ClaudeTranscriptSummary] = []
    @Published private(set) var isRefreshing = false

    private let scanner = ClaudeTranscriptScanner()
    private var source: DispatchSourceFileSystemObject?
    private var watchedFD: CInt = -1
    private var refreshTask: Task<Void, Never>?

    /// A change that arrives while a scan is already running must not be dropped: the scan may
    /// have listed the directory before the new transcript appeared in it.
    private var refreshPending = false

    private init() {}

    // MARK: - Synchronous reads

    /// The conversation's own title for an id learned somewhere else — the `SessionStart` hook,
    /// say, which records a session id but only ever saw the tab's title as its label.
    ///
    /// Synchronous on purpose: an `NSMenu` is built on the main thread while the user is holding
    /// the mouse down, and cannot await anything. It answers from the last completed scan, which
    /// exists because indexing starts at launch.
    func title(forSessionID id: String) -> String? {
        sessions.first { $0.id == id }?.title
    }

    /// The conversations Claude Code started in a directory, newest first.
    func sessions(
        inDirectory path: String,
        excluding: Set<String> = [],
        limit: Int = 5
    ) -> [ClaudeTranscriptSummary] {
        sessions
            .lazy
            .filter { $0.resumeDirectory == path && !excluding.contains($0.id) }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: - Lifecycle

    /// Index once, then keep up with the store. Called at launch so the first ⌘⇧C is instant.
    func start() {
        refresh()
        watch()
    }

    func refresh() {
        guard refreshTask == nil else {
            refreshPending = true
            return
        }
        isRefreshing = true
        refreshTask = Task { [scanner] in
            let found = await scanner.scan()
            self.sessions = found
            self.refreshTask = nil
            if self.refreshPending {
                self.refreshPending = false
                self.refresh()
            } else {
                self.isRefreshing = false
            }
        }
    }

    /// A new conversation creates a *file*, which shows up as a write on its project directory —
    /// and a brand-new project directory shows up as a write on the store itself. Watching only
    /// the store catches the second but not the first, so this is a coarse trigger: any change
    /// under the store re-indexes, and the cache makes that nearly free.
    private func watch() {
        source?.cancel()
        source = nil
        if watchedFD >= 0 {
            close(watchedFD)
            watchedFD = -1
        }

        let fd = open(ClaudeTranscriptScanner.storeURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename],
            queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = src.data
            self.refresh()
            if flags.contains(.delete) || flags.contains(.rename) {
                self.watch()
            }
        }
        src.resume()
        source = src
    }
}
