import Foundation
import OSLog

/// Custom fork (Slice 7): the conversations Claude Code has stored for a directory, newest first.
///
/// This is the fallback behind "Revive Claude Session". `ClaudeSessionRegistry` can only bind a
/// conversation to a tab from the moment its hook is installed, so a tab restored from before that
/// — or a tab whose `claude` was started somewhere the hook could not see — has no binding at all.
///
/// Rather than show nothing, the menu offers what is *provable* from disk: the conversations that
/// ran in this tab's working directory, each under the name the conversation gave itself. That is
/// not a guess about which tab owned them, and it is not the `--resume` picker either.
///
/// Since Slice 8 this file no longer reads the store — `ClaudeTranscriptIndex` does, once, for the
/// whole store, and this is the directory-scoped view of it. The full list lives in ⌘⇧C.
enum RecentClaudeSessions {
    /// How much of a transcript to read at a time looking for its first human sentence, and how
    /// far in to give up.
    ///
    /// 🔴 A single 96KB read was tried first and left two of his six most recent conversations
    /// labelled "None": a session that opens with a long tool preamble has no user message inside
    /// the first chunk at all. Read in chunks and stop at the first hit instead — most resolve in
    /// the first one, and a session that has said nothing human in 2MB has no label worth showing.
    private static let labelChunkBytes = 256 * 1024
    private static let labelMaxBytes = 2 * 1024 * 1024

    /// Claude Code stores a directory's transcripts under a flattened form of its path:
    /// `/Users/mahmutsalman` -> `-Users-mahmutsalman`.
    ///
    /// 🔴 Forward only. `/`, `.` and `_` all become `-`, so the mapping is not invertible: the real
    /// directory `-Users-x-blender-parallel-test-job-02` came from `~/blender-parallel-test/job-02`,
    /// where one of those dashes was a slash and one was a literal dash. Anything that needs the
    /// real path must find a candidate and flatten it forwards to compare.
    static func flattenedDirectoryName(forPath path: String) -> String {
        var flattened = ""
        for ch in path {
            flattened.append(ch == "/" || ch == "." || ch == "_" ? "-" : ch)
        }
        return flattened
    }

    static func transcriptDirectory(forPath path: String) -> URL {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
            .appendingPathComponent(flattenedDirectoryName(forPath: path))
    }

    /// The stored conversations for a directory, newest first.
    ///
    /// Now a thin read of `ClaudeTranscriptIndex`, which has already scanned the whole store. The
    /// directory listing, the mtime sort and the byte floor that used to live here are gone — each
    /// of them was wrong in a way that showed: the sort because dozens of transcripts share an
    /// mtime, the floor because it ate three real conversations while missing the junk one.
    ///
    /// 🔴 Stays synchronous. It is called while an `NSMenu` is being built, which cannot await.
    ///
    /// - Parameter excluding: ids already offered from the tab's own recorded history, so the menu
    ///   never lists the same conversation twice.
    @MainActor
    static func sessions(
        forPath path: String,
        excluding: Set<String> = [],
        limit: Int = 5
    ) -> [ClaudeSessionRef] {
        ClaudeTranscriptIndex.shared
            .sessions(inDirectory: path, excluding: excluding, limit: limit)
            .map { summary in
                ClaudeSessionRef(
                    id: summary.id,
                    label: summary.title,
                    cwd: summary.resumeDirectory ?? path,
                    recordedAt: summary.lastActivity)
            }
    }

    /// The conversation's opening words — the only human-readable handle these files carry, because
    /// Claude Code writes no summary record into a transcript.
    /// Exposed to `ClaudeTranscriptScanner`, which uses it as the last rung of its label
    /// fallback chain for the handful of transcripts Claude Code never titled.
    static func firstHumanSentence(in url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var buffer = Data()          // only the bytes not yet parsed
        var consumed = 0
        while consumed < labelMaxBytes {
            guard let chunk = try? handle.read(upToCount: labelChunkBytes), !chunk.isEmpty else { break }
            consumed += chunk.count
            buffer.append(chunk)

            // The last line of a chunk is usually truncated; leave it for the next round, and drop
            // everything before it so a later chunk never re-parses lines already seen.
            guard let lastNewline = buffer.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            let complete = buffer[..<lastNewline]
            defer { buffer = Data(buffer[buffer.index(after: lastNewline)...]) }

            for line in complete.split(separator: UInt8(ascii: "\n")) {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      object["type"] as? String == "user",
                      let message = object["message"] as? [String: Any]
                else { continue }

                guard let text = Self.text(of: message["content"]), Self.isHumanOpening(text) else { continue }

                let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return collapsed.count > 60 ? String(collapsed.prefix(59)) + "\u{2026}" : collapsed
            }
        }
        return nil
    }

    private static func text(of content: Any?) -> String? {
        if let string = content as? String { return string }
        if let parts = content as? [[String: Any]] {
            let joined = parts
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined(separator: " ")
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    /// Filters openings that are not something he typed: tool results, injected reminders,
    /// slash-command bodies, and the preamble of a conversation resumed after compaction.
    private static func isHumanOpening(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 3 else { return false }
        if trimmed.hasPrefix("<") { return false }
        if trimmed.hasPrefix("Caveat:") { return false }
        if trimmed.hasPrefix("Base directory for this skill:") { return false }
        if trimmed.hasPrefix("This session is being continued") { return false }
        return true
    }
}
