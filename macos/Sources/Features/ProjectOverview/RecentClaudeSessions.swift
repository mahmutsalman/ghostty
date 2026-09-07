import Foundation
import OSLog

/// Custom fork (Slice 7): the conversations Claude Code has stored for a directory, newest first.
///
/// This is the fallback behind "Revive Claude Session". `ClaudeSessionRegistry` can only bind a
/// conversation to a tab from the moment its hook is installed, so a tab restored from before that
/// — or a tab whose `claude` was started somewhere the hook could not see — has no binding at all.
///
/// Rather than show nothing, the menu offers what is *provable* from disk: the conversations that
/// ran in this tab's working directory, with their own first words as labels. That is not a guess
/// about which tab owned them, and it is not the `--resume` picker either — it is a short, named,
/// directory-scoped list.
enum RecentClaudeSessions {
    /// Skip transcripts smaller than this: a session opened and abandoned is noise.
    private static let minimumBytes = 2_000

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
    static func transcriptDirectory(forPath path: String) -> URL {
        var flattened = ""
        for ch in path {
            flattened.append(ch == "/" || ch == "." || ch == "_" ? "-" : ch)
        }
        return FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
            .appendingPathComponent(flattened)
    }

    /// The stored conversations for a directory, newest first.
    ///
    /// - Parameter excluding: ids already offered from the tab's own recorded history, so the menu
    ///   never lists the same conversation twice.
    static func sessions(
        forPath path: String,
        excluding: Set<String> = [],
        limit: Int = 5
    ) -> [ClaudeSessionRef] {
        let dir = transcriptDirectory(forPath: path)
        guard let names = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles])
        else { return [] }

        let candidates: [(URL, Date)] = names.compactMap { url in
            guard url.pathExtension == "jsonl" else { return nil }
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate,
                  (values.fileSize ?? 0) >= minimumBytes
            else { return nil }
            let id = url.deletingPathExtension().lastPathComponent
            guard !excluding.contains(id), UUID(uuidString: id) != nil else { return nil }
            return (url, modified)
        }

        return candidates
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map { url, modified in
                ClaudeSessionRef(
                    id: url.deletingPathExtension().lastPathComponent,
                    label: firstHumanSentence(in: url),
                    cwd: path,
                    recordedAt: modified)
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
