# ADR-0006 — A window over the whole transcript store, and why that does not contradict ADR-0005

**Date**: 2026-09-07
**Status**: accepted
**Amends**: ADR-0005

## Context

ADR-0005 gave a tab the ability to revive the conversation that ran in it. Measured the same evening,
that was not enough:

- The registry only knows sessions its `SessionStart` hook watched **live**. The ten conversations
  lost to the 2026-09-06/07 shutdown — the incident that motivated ADR-0005 — are offered nowhere,
  because the hook did not exist when they died.
- The directory fallback showed an arbitrary five. Every one of his sessions runs from `~`, so "this
  folder" is one bucket holding everything, and the cap decided what he saw.
- That fallback sorted on the file's modification date. **48 of 162 transcripts share an mtime with
  another file** — nine of them at `Sep 7 02:09` — so the order was effectively arbitrary.
- Labels came from his opening sentence, producing menu items like
  `Revive "we have ghosty kinesin app.[Image #1] [Imag…"`.

Meanwhile every transcript already carries `{"type":"ai-title","aiTitle":"…"}` — a name the
conversation gave itself, re-emitted as it grows, present in **154 of 156**. Nothing in the app read
it.

## Decision

Index the whole store — `~/.claude/projects/*/*.jsonl` — and present it as a window on **⌘⇧C**:
newest first, grouped by day, searchable, each row carrying the conversation's own title, the last
thing he said and the last thing Claude said. Resume from there in a new tab.

Both mechanisms stay. The context menu answers *"what ran in THIS tab"*; the window answers *"what
have I been working on"*. Since this ADR they share one index and one label chain, so the menu got
the good titles for free.

### Why this is not the alternative ADR-0005 rejected

ADR-0005 rejected "scan `~/.claude/projects/*.jsonl` for the newest transcript" because it "cannot
distinguish nine concurrent sessions, and picks a wrong one silently". **That rejection stands, and
it is about automatic attribution.** Guessing which tab owned a conversation is a guess, and a wrong
guess is silent — you land in the wrong conversation and may not notice.

A list a human reads and picks from contains no guess and nothing silent. He sees the title, the
time, the folder and the last exchange, and chooses. The failure mode 0005 refused does not exist
here.

Worth recording plainly: `RecentClaudeSessions`, shipped in the same batch as ADR-0005, *already*
scanned that store. The ADR as written was narrower than the code beside it.

## The measurements this rests on

All taken against the real store on 2026-09-07, read-only.

| | |
|---|---|
| transcripts / directories / bytes | 162 · 54 · 1.7 GB |
| after filtering subagents and empties | **156** |
| `ai-title` present | **154 / 156** |
| `last-prompt` present | 156 / 156 |
| `cost-state` present | 43 / 162 — a badge, never a column |
| whole-tree index, title + last exchange + timestamps | **~240 ms** |
| transcripts sharing an mtime with another file | 48 / 162 |
| sessions reporting `cwd == ~` | 51, and nearly every recent one |

## Consequences

- **Nothing is cached to disk.** A cold index is 240 ms. A persisted cache would buy nothing
  measurable and would add a schema, a version bump and a staleness bug class — the class
  `projects.json` needed six schema versions to tame. Revisit past ~1000 transcripts.
- **Order by the timestamps inside the transcript, never by mtime.** See the table.
- **No minimum file size.** The shipped version had one, at 2 000 bytes, and it is the wrong tool
  twice: a floor low enough to matter catches nothing (the one junk transcript is 2 098 bytes) and a
  floor high enough to catch it eats three real, titled conversations of 839, 1 653 and 1 656 bytes.
  What a transcript *contains* decides. Subagent transcripts are excluded by their directory prefix
  instead, because they are 66 KB each and carry prompts and replies of their own — no content
  filter would ever drop them.
- **The flattened directory name is never inverted.** `/`, `.` and `_` all become `-`, so the
  mapping is lossy: the real directory `-Users-mahmutsalman-blender-parallel-test-job-02` came from
  `~/blender-parallel-test/job-02`, one dash a slash and one a literal dash. The launch directory is
  found by flattening candidates *forwards* and comparing.
- **The launch directory needs an ancestor walk.** A session opening with pasted images pushes its
  first `user` record past the head window, and one that `cd`s deeper never records the launch
  directory again. 28 of 157 have no directly matching `cwd`; walking up from a path they did record
  recovers 25, because everything they recorded is below where they started. Three contain no `cwd`
  at all and stay unknown, which is correct.
- **Resuming never types `cd`.** The directory is passed as surface configuration and `chdir`-ed
  before the shell starts, so a path read out of JSON never reaches a shell as text and needs no
  quoting. `initialInput` rather than `command`, so `claude` runs under his login shell with the
  PATH his profile sets.
- **The window does not hide when it loses key status**, diverging from `ProjectOverviewController`.
  Resuming activates a terminal window, so the window loses key status as part of doing its job, and
  `TerminalController.newTab` can raise a sheet on the parent. Dismissal is explicit: Esc, or a
  resume that succeeded.
- **`isLive` is not stored on a summary.** It is not a property of a file, it changes while the
  window is open, and caching it alongside the rest would freeze it. It is read from
  `ClaudeSessionRegistry` at draw time.
- 🔴 **The store is on a deletion timer.** `cleanupPeriodDays` defaults to **30**, and the oldest
  surviving transcript was 34 days old with `~/.claude/.last-cleanup` stamped that morning. A window
  over a store that silently evaporates is the Quick Capture scar again, so
  `~/.claude/settings.json` now sets `cleanupPeriodDays: 3650`. **This feature is only as good as
  that setting** — outside the repo, and worth re-checking after any Claude Code settings reset.
- 🔴 **⌘⇧J could not be used, and the reason generalises.** `super+shift+j` is a Ghostty *default*
  keybind (`write_screen_file`), so the terminal surface claimed the key before the main menu saw
  it: the item existed, the action was wired, and the window silently never opened. Grepping
  `src/config/` finds nothing, because the defaults are not literal strings there.
  **`ghostty +list-keybinds` is the instrument** — ask the built app, not the source. It says
  `dfgjptvwz` are taken for `super+shift+<letter>`, which with `MainMenu.xib`'s own `bfhjmo` leaves
  `aceiklnqrsuxy`. ⌘⇧C is free at all three layers (defaults, his config, the xib).

## Alternatives rejected

- **Persist the index.** 240 ms cold. See Consequences.
- **Un-flatten the project directory name** to get the launch directory. Provably lossy; see above.
- **Watch all 54 project directories** so the list updates as a live session appends. 54 file
  descriptors, and it still misses in-place growth of the file a running `claude` is appending to.
  The window re-indexes when it opens and when it becomes key, which is when he can see it.
- **Wrap `claude --resume`'s picker.** It has no titles to show, and it would couple the fork to the
  CLI's output format.
- **Show `totalDuration` from `cost-state`.** It accumulates idle time across resumes — values like
  2 861 minutes for a day's work — so it is not session length and is not displayed at all.
