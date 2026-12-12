import AppKit
import Combine
import OSLog

/// Custom fork: conversations he starred in ⌘⇧C, and one click that opens all of them.
///
/// Different from Restore Claude Tabs (⌘⇧R), which brings back whatever HAPPENED to be open. This is
/// the set he CHOSE — "when I open my computer, one button, my sessions are back", ready to type
/// into: each opens in its own tab, `claude --resume` already running, and the home-folder trust
/// prompt answered (`ClaudeTrustAutoAnswer`, started by `ClaudeSessionResume`).
///
/// 🔴 Keyed by session id and written to disk on every change. A starred list kept in memory would
/// be gone the one time it matters: after the restart.
@MainActor
final class ClaudeFavorites: ObservableObject {
    static let shared = ClaudeFavorites()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ClaudeFavorites.self))

    static let url: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/claude-favorites.json")

    /// session id -> when it was starred. Starred order is the order they open in.
    @Published private(set) var starred: [String: Date] = [:]

    private init() {
        load()
    }

    var ids: Set<String> { Set(starred.keys) }

    func contains(_ id: String) -> Bool { starred[id] != nil }

    func toggle(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        if starred[id] != nil {
            starred.removeValue(forKey: id)
        } else {
            starred[id] = Date()
        }
        save()
    }

    // MARK: - Opening

    /// What one click would open, in the order they were starred: on disk, and not running anywhere.
    ///
    /// 🔴 A running one is skipped, never opened twice: two `claude` processes appending to one
    /// transcript. A starred conversation whose transcript is gone is skipped too (nothing to resume).
    nonisolated static func toOpen(
        starred: [String: Date],
        sessions: [ClaudeTranscriptSummary],
        running: Set<String>
    ) -> [ClaudeTranscriptSummary] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return starred
            .sorted { $0.value < $1.value }
            .compactMap { byID[$0.key] }
            .filter { !running.contains($0.id) }
    }

    var openable: [ClaudeTranscriptSummary] {
        Self.toOpen(
            starred: starred,
            sessions: ClaudeTranscriptIndex.shared.sessions,
            running: ClaudeSessionRegistry.shared.runningSessionIDs())
    }

    /// Open every favourite that is not already running, as tabs of the front window.
    @discardableResult
    func openAll() -> Int {
        let sessions = openable
        guard !sessions.isEmpty else {
            NSSound.beep()
            return 0
        }
        ClaudeTabSnapshot.shared.trace("favourites clicked: \(sessions.count) to open")
        var opened = 0
        for session in sessions {
            // `.newTab` adds to the front window, and each new tab becomes the front one, so they
            // all land together. With no window open the first one makes it.
            let tab = ClaudeSessionResume.resumeInTab(
                sessionID: session.id, workingDirectory: session.resumeDirectory, in: .newTab)
            ClaudeTabSnapshot.shared.trace(
                "  \(session.id.prefix(8)) \"\(session.title)\" -> new tab: \(tab == nil ? "FAILED" : "ok")")
            if tab != nil { opened += 1 }
        }
        return opened
    }

    // MARK: - Disk

    private func load() {
        guard let data = try? Data(contentsOf: Self.url) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            starred = try decoder.decode([String: Date].self, from: data)
        } catch {
            Self.logger.error("claude-favorites.json did not decode: \(error, privacy: .public)")
        }
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(
                at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(starred).write(to: Self.url, options: .atomic)
        } catch {
            Self.logger.error("could not write claude-favorites.json: \(error, privacy: .public)")
        }
    }
}
