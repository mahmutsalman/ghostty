import Foundation

/// Custom fork (Slice 6): the persisted model behind the Project Overview.
///
/// A note belongs to a **tab**, keyed by `TerminalWindow.projectNoteID`.
///
/// Keying by working directory was tried first and is wrong for how these terminals are used: a tab
/// is opened, `claude` is started in it from `~`, and the project is named in conversation. The
/// shell never leaves the home directory, so every tab reports the same cwd — one shared note across
/// every project, which is exactly the bug it looked like.
///
/// The id is generated per tab and carried through window restoration, so notes survive a quit.
/// Stored in `~/Library/Application Support/Ghostty/projects.json`, alongside `stream-color.json`.
struct ProjectNoteDocument: Codable {
    /// Bumped whenever a change would make an older build **lose data**, which is not the same as
    /// making it unable to read the file.
    ///
    /// v2 changed what a key *means* (working directory path -> per-tab id), so v1 entries are
    /// dropped on load rather than shown against the wrong tabs.
    ///
    /// v3 added session images. An earlier note here claimed a new *optional* field needs no bump.
    /// That is true for reading and false for writing: `ProjectNoteStore.flush()` re-encodes the
    /// **whole document**, so a v2 binary that loaded a v3 file would silently strip the image
    /// fields from *every* session on its next write -- the per-key `updatedAt` merge does not
    /// protect against that. The bump makes flush()'s `schemaVersion >` guard fire in the old
    /// build instead, which refuses to write and preserves the file.
    ///
    /// Cost, stated plainly: an older build silently stops persisting note edits (it logs a
    /// warning). Acceptable, because only one build is ever the daily driver.
    /// v4 changed what a key *means* again: from a bare per-tab UUID to a prefixed key that is
    /// either `project:<git root>` or `tab:<uuid>` (see `SessionKey`). Unlike the v1→v2 change,
    /// **v3 entries are NOT dropped** — they are kept as unattached sessions and offered in the
    /// overview's rescue row, because by now they hold real images and notes.
    ///
    /// v5 added motion media (`motion`, `sourceRelativePath`). Both are optional and v4 files decode
    /// unchanged, so no entry is dropped — but the bump is still required, for the same reason v3
    /// needed one: `flush()` re-encodes the whole document, so a v4 binary would silently strip the
    /// new fields from every session on its next write. The `schemaVersion >` guard makes the older
    /// build refuse to write instead.
    ///
    /// v6 added `claudeSessions` — which Claude Code conversation last ran in a tab, so it can be
    /// revived after a restart. Optional and v5 files decode unchanged, but the bump is required
    /// for the same reason v3 and v5 needed one: `flush()` re-encodes the whole document, so a v5
    /// binary would strip the recorded sessions from every entry on its next write.
    static let currentVersion = 6

    var schemaVersion: Int = ProjectNoteDocument.currentVersion

    /// Keyed by `TerminalWindow.projectNoteID.uuidString`.
    var notes: [String: ProjectNote] = [:]
}

struct ProjectNote: Codable {
    var text: String = ""

    /// Wall-clock time of the last edit. This is the merge key when two Ghostty instances write the
    /// same file, so it must be wall clock and never a monotonic clock.
    var updatedAt: Date = Date()

    /// The images (and, later, voice memos) attached to this session. Sidecar files -- see
    /// `ProjectAttachment`.
    var attachments: [ProjectAttachment] = []

    /// The project directory this note was last attached to, remembered so an unattached session
    /// can say what it belonged to instead of showing a bare UUID.
    var projectPath: String?

    /// A human label for the tab this note was last seen on, for the same reason. Set from the
    /// tab's title, which is often the one thing that identifies an old session.
    var lastTitle: String?

    /// Which attachment is currently *shown*: the hero of the overview card and the watermark
    /// behind this tab's terminal text. `nil` means show nothing.
    ///
    /// Resolution is deliberately forgiving: if this points at an id that is no longer in
    /// `attachments` we fall back to the first image rather than showing nothing, and the next
    /// write heals the value. A dangling id must never blank a session's picture.
    var activeAttachmentID: UUID?

    /// The attachment to display, applying the fallback above.
    var activeAttachment: ProjectAttachment? {
        if let activeAttachmentID,
           let match = attachments.first(where: { $0.id == activeAttachmentID }) {
            return match
        }
        return attachments.first
    }

    /// FUTURE: a color pinned to the project itself, independent of whatever the live tab happens to
    /// be colored right now. Raw value of `TerminalTabColor`.
    var pinnedColor: Int?

    /// The Claude Code conversations this session has hosted, newest first, capped at
    /// `ProjectNoteStore.claudeSessionHistoryLimit`.
    ///
    /// Recorded live by `ClaudeSessionRegistry` while the tab is running, because after a restart
    /// the tty that identified it has been recycled and the mapping can no longer be recovered.
    var claudeSessions: [ClaudeSessionRef] = []

    /// True when there is nothing worth persisting — used to prune empty entries instead of
    /// accumulating a key for every directory the overview has ever seen.
    ///
    /// 🔴 `attachments.isEmpty` is load-bearing: `ProjectNoteStore.flush()` *deletes* the entry for
    /// any note that reports empty. A session that has images but no text must never be pruned.
    /// `activeAttachmentID` is deliberately not consulted — with no attachments there is nothing
    /// for it to point at, and the note should prune.
    /// 🔴 `claudeSessions.isEmpty` is load-bearing for the same reason as `attachments`: a tab
    /// whose only content is a recorded conversation would otherwise be pruned by `flush()` and
    /// lose exactly the thing "Revive Claude Session" needs.
    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && attachments.isEmpty
            && pinnedColor == nil
            && claudeSessions.isEmpty
    }

    /// Content a human put here, as opposed to bookkeeping. The overview's rescue row lists these:
    /// a tab that merely ran `claude` once is not something to offer rescuing.
    var hasRescuableContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }
}

/// A Claude Code conversation that ran in a tab.
///
/// The id is Claude Code's own session id — the argument to `claude --resume`. The label is the
/// tab's title at the time it was last seen, which for a Claude Code tab is the conversation's
/// summary ("✳ getOrDefault question") and is the only human-readable handle on a bare UUID.
struct ClaudeSessionRef: Codable, Identifiable, Equatable {
    /// Claude Code's session id.
    var id: String
    var label: String?
    var cwd: String?
    var recordedAt: Date
}

/// A voice memo or image attached to a project note.
///
/// Deliberately stores a **relative path to a sidecar file**, never inlined base64: `projects.json`
/// must stay small, human-readable and diffable even once a project has a dozen voice notes on it.
/// Files live under `~/Library/Application Support/Ghostty/ProjectOverview/attachments/`.
///
/// 🔴 **The app never deletes one of these files.** Not on tab close, not on quit, not when the note
/// is pruned, not when the user removes the image from a session. Removing an image drops this
/// entry from `attachments` and leaves the file on disk. See ADR-0004.
struct ProjectAttachment: Codable, Identifiable {
    enum Kind: String, Codable {
        case image
        case audio
    }

    var id: UUID
    var kind: Kind

    /// Relative to the `attachments/` directory above, e.g. `<noteKey>/<id>.png`.
    var relativePath: String

    var createdAt: Date
    var durationMs: Double?
    var caption: String?

    /// Pixel dimensions of the stored image, so the grid can lay a card out without decoding it.
    /// Optional because a build older than v3 never wrote them.
    var width: Int?
    var height: Int?

    /// A small (320px) sidecar next to the full image. Ten cards with several images each is 30+
    /// decodes on every ⌘⇧O otherwise.
    var thumbRelativePath: String?

    /// Whether this attachment came from something that moves.
    ///
    /// 🔴 The terminal watermark is **always** the still frame in `relativePath`, whatever this
    /// says. Ghostty's background-image renderer decodes PNG and JPEG only —
    /// `renderer/generic.zig:prepBackgroundImage` hands the bytes to `wuffs.png` / `wuffs.jpeg` and
    /// logs "Unsupported file type" for anything else, and `pkg/wuffs` ships no other decoder.
    /// Animating it would mean a new decoder in Zig plus a per-frame texture re-upload per surface.
    ///
    /// So motion is honoured where it is affordable (the ⌘⇧O card) and flattened where it is not
    /// (the watermark behind your code). This field is what lets the card tell the difference.
    enum Motion: String, Codable {
        case gif
        case video
    }

    /// `nil` for a still image — which is every attachment written before v5.
    var motion: Motion?

    /// The original `.gif` / `.mp4` next to the still, relative to `attachments/` like the others.
    ///
    /// Kept verbatim rather than transcoded, so what plays in the card is exactly what was pasted.
    /// `nil` when the source was too large to be worth copying (see `SessionImageStore.maxSourceBytes`),
    /// in which case the still frame is all there is and the card shows it without animating.
    var sourceRelativePath: String?
}
