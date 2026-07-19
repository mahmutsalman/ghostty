# Handoff — 2026-07-19 — Project Overview (Phase 2, Slice 6)

## What shipped

⌘⇧O opens a floating grid of large cards, one per open terminal across every window. Each card
shows the tab's name, its project color, its working directory, and a free-text note. Clicking the
header or the chevron jumps to that tab. Arrow keys move a selection ring, Tab drops into the note,
⌘Return jumps out of one, Esc closes.

| Commit | |
|---|---|
| `4fd84282` | `ProjectNoteStore` backed by `projects.json` |
| `03de3377` | Read-only overlay + menu item (⌘⇧O) |
| `319c61fe` | Editable, persistent notes |
| `922c063f` | Keyboard navigation |
| `a4999673` | **Re-key notes to the tab** + grid layout fix + test repairs |

## The decision that changed mid-build — read this before touching the store

Notes were first keyed by **working directory** (resolved up to the enclosing git root). That was
wrong for how these terminals are actually used: a tab is opened, `claude` is started in it **from
`~`**, and the project is named in conversation. The shell never leaves the home directory, so every
tab reported the same cwd and all of them shared a single note — typing in one card visibly changed
another.

Notes now belong to the **tab**: `TerminalWindow.projectNoteID`, a UUID generated once and carried
through window restoration (restorable state **v8**, optional field so older saved state still
decodes). `projects.json` is at **schema 2**; v1 path-keys can't be mapped onto tabs and are dropped
on load.

**Do not revert this to directory keying.** It looks tidier and it does not match the workflow.

## Verified

- 21 standalone store checks (round trip, cross-instance merge, empty-note pruning, schema-downgrade
  refusal). Ran against a scratch path, never the real notes file.
- `TerminalRestorableTests` green, including new assertions that v5 and v7 fixtures decode with
  `projectNoteID == nil`.
- Overlay opens and renders correctly (confirmed visually).
- Per-tab isolation and the layout fix are built but were **not** re-confirmed visually after
  `a4999673`.

## Open

- ⬜ **Unverified:** notes surviving ⌘Q → relaunch (depends on macOS window restoration actually
  running), and ⌘Return-from-inside-a-note.
- ⬜ **Deferred by design:** voice notes and images. `ProjectAttachment` is reserved in the schema and
  unused — sidecar files under `.../Ghostty/ProjectOverview/attachments/`, never inline base64.
- ⬜ `docs/tasks.md` is stale and DERIVED — regenerate with `/replan-from-here`, never hand-edit.
- Orphaned notes (from permanently closed tabs) accumulate in `projects.json`. **Intentional.** No
  TTL, no auto-cleanup — nothing here deletes notes on a timer.

## Gotchas worth keeping

- SwiftUI `onKeyPress` and the two-parameter `onChange` are **macOS 14+**; this app deploys to
  **13.0**. Key handling therefore lives in `ProjectOverviewWindow.keyDown`, which is better anyway:
  `firstResponder is NSTextView` is the reliable "is the user typing a note right now?" test.
- New files under `macos/Sources/Features/` need **no** pbxproj edit (synchronized file group).
- Relaunching right after `pkill` fails with `Launchd job spawn failed (162)`. Wait a few seconds and
  retry, or `lsregister -f` the bundle.
- `projects.json` lives at a fixed path, not a bundle-id-derived one, so the debug build and the real
  Ghostty **share notes**.
- Fixed two pre-existing test failures from `351b7e18`, which removed `.green` from the palette
  without updating its fixtures. Raw value 7 is `.emerald` in the 18-color palette.
