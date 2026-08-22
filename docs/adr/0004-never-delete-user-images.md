# ADR-0004 — The app never deletes a session image

**Status**: Accepted (2026-08-22)

## Context

Session images are user-supplied content: a screenshot he pasted to mark what a terminal is for.
They live as sidecar files under
`~/Library/Application Support/Ghostty/ProjectOverview/attachments/<session>/`.

Every instinct in this design pushes toward a cleanup pass. Sessions are keyed by a per-tab UUID
that is regenerated whenever restoration does not fire, so orphaned keys — and orphaned image files
— accumulate. A "reclaim space" button, a TTL, an on-launch sweep of unreferenced files: each looks
obviously correct.

Mahmut has already lost months of work to exactly that reasoning. NotesWithAudioAndVideo's Quick
Capture deleted rows and files seven days after creation, on every startup, with no warning. He had
been using it as his primary capture method. See
`~/.claude/notes/destructive-auto-cleanup-guardrails.md`.

## Decision

**The app never deletes an image file.** Not on tab close, not on quit, not when a note is pruned,
not when the user removes an image from a session, not on a timer, not behind a flag.

| Event | File |
|---|---|
| Tab closed | kept |
| ⌘Q / crash | kept |
| Note pruned by `flush()` for being empty | kept |
| User picks "Remove from Session" | kept — the JSON entry goes, the file stays |
| Anything else | kept |

Supporting choices:

- The remove control is labelled **"Remove from Session (keeps the file)"**. The wording is the
  feature; a bare "Remove" would imply deletion.
- There is no ⌫ shortcut in the thumbnail strip. No destructive keystroke belongs in a photo grid.
- Every thumbnail has **Reveal in Finder**. Pruning is the user's job, in Finder, where the Trash
  makes it undoable.
- `ProjectNote.isEmpty` consults `attachments.isEmpty`, so a session with images and no text is
  never pruned by `ProjectNoteStore.flush()` — the one line in the store that can delete a note.

## Consequences

- Orphaned files accumulate. At 1600px a PNG is ~0.5–2 MB, so ten sessions × ten images ≈ 100 MB
  worst case. That is the price and it is documented rather than optimised away.
- If disk pressure ever makes this a real problem, the answer is a *report* — "these files are not
  referenced by any session, here they are in Finder" — never an automatic delete.

## The question to ask before ever reversing this

*If he treated this space as his main storage, would he lose everything, silently?*

For images he pasted to identify 20-hour work sessions, the answer is yes.
