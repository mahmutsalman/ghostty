import AppKit
import Combine
import OSLog

/// Custom fork (his ask 2026-12-16): his OWN name for a conversation, set by right-click → Rename… in ⌘⇧C.
/// "In the long run I forget what they are for. If I assign names to them then I can remember."
///
/// Claude's generated title stays (shown dimmed next to his name); his name wins on the row and is searched.
/// 🔴 Keyed by session id and written to disk on every change (like `ClaudeFavorites`): a name kept in memory
/// would be gone after the next restart. The transcript itself is never touched (a live `claude` writes it).
@MainActor
final class ClaudeSessionNames: ObservableObject {
    static let shared = ClaudeSessionNames()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: String(describing: ClaudeSessionNames.self))

    static let url: URL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ghostty/claude-names.json")

    /// session id -> his name for it
    @Published private(set) var names: [String: String] = [:]

    // MARK: - Descriptions + Focus (his ask 2026-12-16)
    // "a one-sentence description … because we may have tabs with the same colour" and "a toggle … only those
    // will remain here … the others invisible … so that I can focus". Keys: a conversation id (tab running
    // claude: follows it after a restart) or a plain tab's key. Both on disk at every change.

    static let descriptionsURL = url.deletingLastPathComponent().appendingPathComponent("claude-tab-descriptions.json")
    static let focusURL = url.deletingLastPathComponent().appendingPathComponent("claude-focus.json")
    private struct FocusFile: Codable { var on: Bool; var keys: [String] }

    @Published private(set) var descriptions: [String: String] = [:]
    @Published private(set) var focus: Set<String> = []
    @Published private(set) var focusOn = false

    func describe(_ key: String, as text: String) {
        let clean = String(Self.clean(text).prefix(120))
        if clean.isEmpty { descriptions.removeValue(forKey: key) } else { descriptions[key] = clean }
        write(descriptions, to: Self.descriptionsURL)
        TabSidebar.setNeedsRefresh()
    }

    func setFocus(_ keys: Set<String>) { focus = keys; saveFocus() }
    func toggleFocus(_ key: String) { if focus.contains(key) { focus.remove(key) } else { focus.insert(key) }; saveFocus() }
    func setFocusOn(_ on: Bool) { focusOn = on; saveFocus() }

    private func saveFocus() {
        write(FocusFile(on: focusOn, keys: focus.sorted()), to: Self.focusURL)
        TabSidebar.setNeedsRefresh()
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(value).write(to: url, options: .atomic)
        } catch { Self.logger.error("could not save \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)") }
    }

    private init() {
        load()
        if let d = try? Data(contentsOf: Self.descriptionsURL), let v = try? JSONDecoder().decode([String: String].self, from: d) { descriptions = v }
        if let d = try? Data(contentsOf: Self.focusURL), let v = try? JSONDecoder().decode(FocusFile.self, from: d) { focus = Set(v.keys); focusOn = v.on }
    }

    func name(_ id: String) -> String? { names[id] }

    /// Empty or whitespace clears the name (the row shows Claude's title again).
    func set(_ id: String, to name: String) {
        guard UUID(uuidString: id) != nil else { return }
        let clean = Self.clean(name)
        if clean.isEmpty { names.removeValue(forKey: id) } else { names[id] = clean }
        save()
        TabSidebar.setNeedsRefresh()          // the sidebar shows the same name
    }

    nonisolated static func clean(_ name: String) -> String {
        String(name.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    /// Right-click → Rename…: a small sheet with his current name (or Claude's title) ready to edit.
    func promptRename(_ id: String, current: String) {
        let alert = NSAlert()
        alert.messageText = "Name this conversation"
        alert.informativeText = "Your own name, so you remember what it is for. Leave it empty to go back to Claude's title."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = names[id] ?? current
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        set(id, to: field.stringValue)
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.url) else { return }
        do { names = try JSONDecoder().decode([String: String].self, from: data) }
        catch { Self.logger.error("claude-names.json unreadable: \(error.localizedDescription, privacy: .public)") }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(names).write(to: Self.url, options: .atomic)
        } catch {
            Self.logger.error("could not save claude-names.json: \(error.localizedDescription, privacy: .public)")
        }
    }
}
