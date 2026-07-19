import Foundation

/// Custom fork (Slice 6): the persisted model behind the Project Overview.
///
/// A note answers "what was I doing here?" for a *project*, not for a tab. Tabs are opened, closed
/// and reopened constantly; the project outlives all of that. So notes are keyed by the terminal's
/// working directory (resolved to its enclosing git repository — see `ProjectNoteStore.key(forPwd:)`)
/// and stored in `~/Library/Application Support/Ghostty/projects.json`, alongside the
/// `stream-color.json` bridge file.
struct ProjectNoteDocument: Codable {
    /// Bumped only when a change would break an older build's ability to read the file. Adding a
    /// new *optional* field or populating `ProjectNote.attachments` does not require a bump.
    static let currentVersion = 1

    var schemaVersion: Int = ProjectNoteDocument.currentVersion

    /// Keyed by canonicalized project path (see `ProjectNoteStore.key(forPwd:)`).
    var notes: [String: ProjectNote] = [:]
}

struct ProjectNote: Codable {
    var text: String = ""

    /// Wall-clock time of the last edit. This is the merge key when two Ghostty instances write the
    /// same file, so it must be wall clock and never a monotonic clock.
    var updatedAt: Date = Date()

    /// FUTURE (voice notes + screenshots): always empty in v1, but present in the schema so a later
    /// build can populate it without a version bump breaking v1 readers.
    var attachments: [ProjectAttachment] = []

    /// FUTURE: a color pinned to the project itself, independent of whatever the live tab happens to
    /// be colored right now. Raw value of `TerminalTabColor`.
    var pinnedColor: Int?

    /// True when there is nothing worth persisting — used to prune empty entries instead of
    /// accumulating a key for every directory the overview has ever seen.
    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && attachments.isEmpty
            && pinnedColor == nil
    }
}

/// FUTURE: a voice memo or image attached to a project note.
///
/// Deliberately stores a **relative path to a sidecar file**, never inlined base64: `projects.json`
/// must stay small, human-readable and diffable even once a project has a dozen voice notes on it.
/// Files live under `~/Library/Application Support/Ghostty/ProjectOverview/attachments/`.
struct ProjectAttachment: Codable, Identifiable {
    enum Kind: String, Codable {
        case image
        case audio
    }

    var id: UUID
    var kind: Kind

    /// Relative to the `attachments/` directory above.
    var relativePath: String

    var createdAt: Date
    var durationMs: Double?
    var caption: String?
}
