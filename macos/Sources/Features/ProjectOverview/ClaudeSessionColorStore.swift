import AppKit
import Combine
import OSLog

/// Custom fork (Slice 9): remembers the tab colour each Claude Code conversation ran under.
///
/// He colours the tabs that matter. In ⌘⇧C every conversation looked the same, so the colour that
/// told him "this one is important" was lost the moment the tab closed. This keeps it, keyed by
/// session id, so the list can show it and a resume can put it back on the new tab.
///
/// 🔴 Keyed by **session id**, never by tab or tty. A tab hosts many conversations over its life and
/// macOS recycles ttys; the session id is the one thing that names the conversation itself.
///
/// 🔴 Only colours HE chose are recorded (`TerminalWindow.userTabColor`). The ProjectTwitch `!color`
/// bridge recolours the active tab for viewers; saving that would let chat paint his history.
@MainActor
final class ClaudeSessionColorStore: ObservableObject {
    static let shared = ClaudeSessionColorStore()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ClaudeSessionColorStore.self))

    /// Next to `projects.json`. Hex strings rather than the enum's raw Int, so the file reads with
    /// `cat` and survives the palette being reordered.
    static let url: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/claude-session-colors.json")

    struct Entry: Codable, Equatable {
        var hex: String
        var setAt: Date
    }

    /// session id -> colour. Published so an open ⌘⇧C repaints when a tab is recoloured.
    @Published private(set) var entries: [String: Entry] = [:]

    private init() {
        load()
    }

    // MARK: - Reading

    func color(for sessionID: String) -> TerminalTabColor? {
        guard let hex = entries[sessionID]?.hex else { return nil }
        let color = TerminalTabColor.closest(toHex: hex)
        return color == .none ? nil : color
    }

    // MARK: - Writing

    /// Record what the tab running this conversation is coloured. `.none` clears it, because
    /// picking "None" from the palette is a decision too.
    func set(_ color: TerminalTabColor, for sessionID: String) {
        guard UUID(uuidString: sessionID) != nil else { return }
        if let hex = color.hex {
            if entries[sessionID]?.hex == hex { return }   // focus changes call this constantly
            entries[sessionID] = Entry(hex: hex, setAt: Date())
        } else {
            guard entries[sessionID] != nil else { return }
            entries.removeValue(forKey: sessionID)
        }
        save()
    }

    /// For a tab that is NOT running `claude` right now: give its last conversation the tab's colour,
    /// but only if that conversation has none yet. A live tab always wins over this guess.
    func setIfAbsent(_ color: TerminalTabColor, for sessionID: String) {
        guard color != .none, entries[sessionID] == nil else { return }
        set(color, for: sessionID)
    }

    // MARK: - Disk

    private func load() {
        guard let data = try? Data(contentsOf: Self.url) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([String: Entry].self, from: data)
        } catch {
            Self.logger.error("claude-session-colors.json did not decode: \(error, privacy: .public)")
        }
    }

    /// Written immediately: colours change a few times a day, and a debounce would only add a window
    /// in which a quit loses one.
    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(entries).write(to: Self.url, options: .atomic)
        } catch {
            Self.logger.error("could not save session colours: \(error, privacy: .public)")
        }
    }
}
