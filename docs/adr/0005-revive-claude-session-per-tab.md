# ADR-0005 — Revive a tab's Claude Code session, keyed by tab and never by tty

**Date**: 2026-09-07
**Status**: accepted

## Context

`window-save-state = always` brings the *tabs* back after a shutdown. It cannot bring back what was
running in them. Measured 2026-09-07: nine Claude Code sessions died in a single shutdown, and
recovering them meant reading `claude --resume`'s picker and matching conversations to tabs by
memory. `bin/ship` already carries a workaround for the self-inflicted version of this — it writes
the session list to the Desktop before quitting — which is evidence the problem is real and
recurring.

Only the `claude` process knows its own session id. Nothing in the terminal can observe it.

## Decision

A Claude Code `SessionStart` hook records `tty -> session id` in `~/.claude/tab-sessions.json`.
Ghostty watches that file, and while the tab is alive translates the tty into the fork's own
`SessionKey`, persisting the result in `projects.json`. The tab context menu then offers
**Revive "<conversation title>"**, which types `claude --resume <id>` into that tab.

Three rules make it safe:

1. **The tty is never persisted.** macOS recycles tty numbers, so `ttys010` tomorrow is a different
   tab than `ttys010` today. Storing the tty and resolving it after a restart would eventually
   revive one tab's conversation into another tab. The translation happens live; only the
   `SessionKey` is written to disk.

2. **The hook fails closed.** The first version walked up the process tree for the first ancestor
   with a tty. Measured the same day: a `claude` with no controlling terminal made that walk climb
   *past* it and record the session against an unrelated parent's terminal. It now finds the
   `claude` ancestor specifically and records nothing if that process has no tty.

3. **Recorded under the tab key, not only the project key.** `SessionKey.resolve` returns a
   *project* key inside a git root, and two tabs in one repo share it. Both keys are written; the
   tab's own history is read first, so the project key only serves a fresh tab that has never
   hosted a conversation.

## Consequences

- `projects.json` goes to schema **v6**. `claudeSessions` counts toward `ProjectNote.isEmpty`, or
  `flush()` would prune the entry and delete the very record this feature reads.
- The rescue row now filters on `hasRescuableContent` (text or images) rather than `!isEmpty`, so
  tabs that merely ran `claude` do not clutter ⌘⇧O.
- A global `SessionStart` hook now runs on every `claude` start, everywhere — a few milliseconds of
  `ps` and a small atomic JSON write.
- The menu is disabled with an explanation while a `claude` is live in that tab, because typing a
  resume command into a running conversation would land as a prompt inside it.
- History is capped at 5 per key. Beyond that this becomes the picker it exists to replace.

## Alternatives rejected

- **Match by working directory.** Every one of his sessions reports `~` — the same reason session
  images had to stop keying by directory (ADR/schema v4). It identifies nothing.
- **Scan `~/.claude/projects/*.jsonl` for the newest transcript.** Cannot distinguish nine
  concurrent sessions, and picks a wrong one silently.
- **Extend `undo-timeout` instead.** Ghostty's own undo restores a closed tab with its process
  intact, but it holds the live surfaces in memory to do it, and it cannot survive a shutdown.
  Complementary, not a substitute.
