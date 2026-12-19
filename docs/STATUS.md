# Status — Ghostty Kinesin (custom fork)

**Last updated**: 2026-12-19
**State**: shipped and in daily use. `/Applications/Ghostty Kinesin.app` replaced the official
Ghostty; it is Mahmut's terminal now.

---

## What exists

**Session images.** Each *project* (resolved to its git root) owns a set of images; one is shown as
the hero of its ⌘⇧O card and as a ~15% watermark behind that tab's terminal text. The workflow is
`cd` into the project, run `claude`, and last time's images are already there — even weeks later,
even in a brand-new tab.

**Identity.** Keyed by project, falling back to the tab. Home is explicitly excluded, which is what
prevents the July bug where every un-`cd`-ed tab collided on one key. Two tabs in the same project
deliberately share one set.

**Rescue.** Sessions with no live tab appear in an "Unattached sessions" row in ⌘⇧O; clicking one
merges it into the selected tab. Nothing is ever deleted (ADR-0004).

**Packaging.** Named Ghostty Kinesin, version patched to 1.3.2, signed with a stable Developer ID
so TCC grants survive every rebuild. `ghost-update` installs; `ghost-ship` installs, restarts and
reopens the Claude session.

**Tab notes (12-19).** A panel on the right of every tab. One folder per Claude conversation in
`~/Library/Application Support/Ghostty/TabNotes/`, with `card.json`, pictures and recordings; the card itself names its
conversations, so there is no index to lose. Rules in `TabMemo.swift`. Removing only hides, files stay. Separate from the
per-project notes on `⌘⇧↩`.

**Own tab order (12-19).** Drag a tab in the banner. Only our list, `⌘1`–`⌘9` and next/previous follow it
(`tab-order.json`); the windows never move. Right-click → Sort goes back to ⭐ and colours.

## Shortcuts (all verified live, not assumed)

| | |
|---|---|
| `⌘⇧←` / `⌘⇧→` | previous / next tab — **added by config**, because the built-in `⌘⇧[` / `⌘⇧]` are dead on Turkish-QWERTY-PC |
| `⌃Tab` / `⌃⇧Tab` | same, built in |
| `⌘B` / `⌘⇧B` | previous / next image for this tab |
| `⌘⇧O`, `⌘V` | the grid, and paste an image onto the selected card |
| `⌘⇧C` | Claude Sessions — every conversation on disk, by day, searchable |
| `⌘⇧↩` | project notes panel |
| `⌘⇧R` | **Bring My Last Tabs** — rebuild every window and tab that is missing (12-16) |
| `⌘⇧E` | tabs at the top (banner, default) ↔ tabs on the left (12-19). Ghostty's own bar: right-click the ＋ |
| `⌘⇧L` | open favourite Claude sessions |
| `⌘⇧N` | this tab's notes, pictures and voice on the right, shown or hidden for all tabs (12-19) |

🔴 Three rules learned the hard way: **shortcuts must be ⌘-based menu items** (Ghostty gives Tab and
arrows to the terminal surface before any window handler sees them — ⌥Tab was built, never fired,
and was removed); **never bind punctuation** on this machine's keyboard layout; and 🔴 **check
`ghostty +list-keybinds` before choosing a key, not `grep src/config/`**. Claude Sessions was built
on ⌘⇧J, which is a Ghostty *default* (`write_screen_file`) — the surface claimed the key, the menu
item never fired, and the source grep that was supposed to catch it found nothing because the
defaults are not literal strings there. `+list-keybinds` asks the built app and answers correctly.
For the record it leaves `aceiklnqrsuxy` free for `⌘⇧`.

## Config it depends on

`~/Library/Application Support/com.mitchellh.ghostty/config`:
```
window-save-state = always      # REQUIRED: the default only saves state on a forced quit
font-size = 16                  # stock 13 + three Cmd-+ presses
keybind = super+shift+left=previous_tab
keybind = super+shift+right=next_tab
```

Outside the repo, and the feature degrades silently without them:

- `~/.claude/hooks/record-tab-session.sh`, registered under `SessionStart` in
  `~/.claude/settings.json` — the only way a tab can know which conversation ran in it (ADR-0005).
- 🔴 `"cleanupPeriodDays": 3650` in `~/.claude/settings.json`. **Claude Code deletes transcripts on
  a timer, default 30 days.** Set 2026-09-07; before that the oldest surviving transcript was 34
  days old. ⌘⇧C can only show what the store still has.

## Backed up

Pushed 2026-08-22 to `github.com/mahmutsalman/ghostty`, branch `custom/features`, tracking
`origin/custom/features`. `main` was left at upstream's `2415028fb` on purpose so it stays a clean
mirror — merge **upstream → custom/features**, never the reverse.

## Not done / deferred

- The 10% project-colour wash over the terminal still competes with the watermark; not yet dialled
  down now that images carry identity.
- Watermark opacity/fit live in `UserDefaults` and are read on every apply, but there is no slider.
- Voice notes: `ProjectAttachment.kind` already has `.audio` and nothing implements it.
- VRAM never measured with many image-bearing tabs. Cap is 1600px.
- The three pre-existing orphans show as "an older session" — they predate path recording.

## Decisions

- ADR-0006 — a window over the whole transcript store, and why it does not contradict 0005
- ADR-0005 — revive a tab's Claude session, keyed by tab and never by tty
- ADR-0004 — the app never deletes a session image
- ADR-0003 — per-tab background image via `ghostty_surface_update_config`, no Zig changes
- ADR-0002 — active-tab colour via the ProjectTwitch file bridge

## 2026-12-17 — Autosave every 5 s, and two ways a reboot lost tabs

- Autosave: `ClaudeTabSnapshot` compares open tabs with the disk every 5 s (was 15) and writes real changes,
  forced to the disk, with `<name>.previous` as fallback (`DurableFile`). Right-click on Bring My Last Tabs
  shows "✓ Saved automatically (time)".
- 🔴 Lost: a conversation restored by click whose `claude` never reported running was dropped at the next
  reboot (CamReel, 16:34). Now a restore counts as open (`markRestored`).
- 🔴 Would lose ALL: two reboots before he clicked restore. Now a launch counts only once a `claude` ran in it.
- Tests: `TabAutosaveTests`. ⚠️ `xcodebuild test` hosts the real app, which writes the REAL tabs file; the
  pure tests were run in a scratch Swift package instead.

## 2026-12-16 — Vertical tabs + window-aware "Bring My Last Tabs"

Commits `f5b71910c` (restore) and `dcbb14abb` (sidebar). Unit-tested (32 green in
TabLayoutSnapshotTests + ClaudeTabSnapshotTests + TabSidebarGroupingTests, two sabotages went red).
🟡 **Not yet operated in a real app** — he was working, so the PID-isolated e2e was skipped.
The first ship IS the first real run; check the list below right after it.

**Bring My Last Tabs (⌘⇧R, and the button at the top of the sidebar).** `ClaudeTabSnapshot` now
also writes `~/Library/Application Support/Ghostty/tab-layout.json`: EVERY tab (shell or claude)
with window id (= tabKey of the window's first tab), order, cwd, title, colour, window frame.
`TabRestorePlan.make` merges it with `claude-open-tabs.json` and groups by window; `restoreAll()`
rebuilds window by window (a window still open gets its missing tabs back; a gone one is a new
window at its old frame). Restored keys are forgotten → a second click opens nothing. Entries
older than 7 days drop. Old JSON without windows still decodes (goes to the front window).
⚠️ The layout file only starts being written by the new build — the first restore after the
first ship has no window info for tabs that were never seen by it.

**Vertical tabs.** Native tabs are kept (⌘1–9, state restore, colours all unchanged); the native
bar is hidden with `toggleTabBar` and a SwiftUI sidebar (230 pt) is pinned into
`TerminalViewContainer`. Rows grouped by tab colour (collapsible, persisted), plain tabs last; ✕
goes through the normal close path (confirmation kept); right-click = colour / move to new
window / close. Files: `macos/Sources/Features/Terminal/VerticalTabs/`.

**Check after the first ship** (not verified yet):
- native tab bar stays hidden when new tabs open; sidebar doesn't overlap the titlebar
- click row N selects tab N; ⌘3 still works; fold a group; ✕ asks before closing a busy tab
- ⌘⇧E brings the native bar back
- 2 windows → quit → reopen → one click → 2 windows, same order/colours; second click = nothing

**Known gaps.** Sidebar context menu lacks "Revive Claude Session" and "Rename Tab" (those
helpers are private in TerminalWindow.swift). Titles refresh on a 1.5 s timer.

## 2026-09-07 — Claude sessions: revive a tab, and browse them all

Two slices, both in daily use. See ADR-0005 and ADR-0006.

**Revive, per tab (⌘-right-click a tab).** A `SessionStart` hook writes `tty -> session id` to
`~/.claude/tab-sessions.json`; `ClaudeSessionRegistry` watches it and, while the tab is alive,
translates the tty into a durable `SessionKey`. 🔴 The tty is never persisted — macOS recycles tty
numbers, and a stale one would revive one tab's conversation into another. `projects.json` went to
schema **v6**.

**Claude Sessions (⌘⇧C).** Every conversation Claude Code still has on disk — 156 of them — grouped
by day, searchable, each row showing the conversation's own `ai-title`, the last thing he said and
the last thing Claude said. ↩ resumes in a new tab, ⌘↩ in a new window, ⌥↩ in the current tab,
⌘C copies the command. Live conversations are marked and refuse to resume.

The whole store is 1.7 GB and indexes in **~240 ms**, by reading 64 KB from the front and 256 KB
from the back of each transcript — or the whole file when those two windows would meet, which is
what stops a title buried mid-file from being missed.

What the measurements changed:

- **mtime is unusable for ordering** — 48 of 162 transcripts share one with another file, nine at
  `Sep 7 02:09`. Order comes from the timestamps inside the transcript.
- **`ai-title` exists in 154 of 156** and nothing read it. It is why the menu used to say
  `Revive "we have ghosty kinesin app.[Image #1] [Imag…"` and now says
  `Revive "obs-recording-scene-switch-fix"`.
- **No minimum file size.** The old 2 000-byte floor caught nothing (the junk transcript is 2 098
  bytes) and a floor high enough to catch it eats three real conversations of 839/1 653/1 656 bytes.
- **"Others in this folder" is gone.** All his sessions run from `~`, so it was one bucket holding
  everything and the five it showed were arbitrary.
- **The launch directory needs an ancestor walk** — a session that opens with pasted images pushes
  its first `user` record past the head window. 25 of 28 unmatched transcripts recover that way.

25 unit tests in `macos/Tests/ProjectOverview/`, and the whole thing verified by operating a
PID-isolated copy: ⌘⇧C listed 156 conversations newest-first with LIVE pills on the three that were
running, search narrowed it, and ↩ produced a new tab running
`claude --resume 39d50c75-…` under `-/bin/zsh` with cwd `/Users/mahmutsalman`.

⚠️ `bin/sign-and-install` still copies "resume the newest transcript" to the clipboard before a
quit. ⌘⇧C supersedes that; the line can go next time it is touched.

## 2026-08-22 (evening) — session backgrounds: motion

Shipped, installed as build 17471, all pushed to `origin/custom/features`.

- **⌘⇧O manage/remove** — always-visible thumbnail strip, hover trash/reveal, ⌫, `+` from disk.
- **Denser grid** — cards 340pt → 232pt, columns measured from the window (2–4).
- **GIF / video / YouTube** as session media, playing **behind** the terminal text.
  - Motion cannot use Ghostty's GPU `background-image` path (wuffs ships PNG+JPEG only), so an
    AppKit layer sits under the terminal host and only that surface is drawn translucent.
  - 🔴 Requires `window.isOpaque = false`, or the compositor discards the alpha and the layer is
    invisible while appearing entirely healthy. See `~/.claude/notes/macos-installed-but-invisible.md`.
  - Video is **transcoded on ingest** (960x540, no audio, `fileLengthLimit` ~1.5 Mbps), so source
    size stops mattering and the store stays small.
  - YouTube links are fetched with yt-dlp as a bounded **2-minute** loop; the trim is stated on the
    card. ⚠️ needs yt-dlp ≥ 2026.08.19 (older builds get HTTP 403).
- **⌘⇧↩ project notes panel** — bound to the same store as the card captions.
- **`bin/sendkey` / `bin/winlist`** — PID-exact UI-test helpers. System Events cannot target these
  processes reliably; see `CLAUDE.local.md`.

### Deferred
- ~~Per-tab Claude session resume.~~ **Built 2026-09-07** — see below. The reasoning recorded here
  ("he is changing habit to `cd <project>` first, which removes the need") turned out to be the
  wrong conclusion from a right observation: the sessions really are all in two buckets, and that is
  exactly why a *directory* can never identify one. The answer was a list of titled conversations,
  not a change of habit.
- Watermark opacity slider (`SessionImageOpacity` default, currently 0.15).
- The 10% project-colour wash now competes with the image; consider dialling to 0.

## 2026-12-19 — Tab banner + WindowDeck's two lines, for tabs

Details, traps and how it was tested: `docs/handoff/2026-12-19-tab-banner-and-lines.md`.

- **Banner** (`VerticalTabs/TabBannerView`, `TabBannerLayout`): ⭐ first, then colours, then plain; 1 or 2 rows, then it
  scrolls. All chips have ONE width, so Claude's changing titles never resize the terminals.
- **Lines** (`TabLines/`): 14 pt strip left of the terminal. Grey = hover card (Recent / Most used / ⭐). Blue half = last
  two tabs, orange half = last three. Rules in `TabRecency` (pure), state on disk in `tab-use.json`.
- 🔴 One `LineTouch` and one timer for the whole app (`TabLines.shared`). Per-tab state switches for ever.
- 🔴 A test copy MUST run with `KINESIN_DATA=<scratch>` (`KinesinFiles`), or it overwrites his real tabs.

## 2026-12-19 (afternoon) — Bring My Last Tabs, one after the other

Why: 13 `claude` started at once, and five stayed at "Trust this folder?" for 6–8 minutes. Claude Code 2.1.35x had renamed the
headline the auto-answer looked for ("Accessing workspace:"), and nothing said so.

- **Three loops** (his design): tabs open in the background at a plain prompt → `claude --resume` is typed, ½ s apart, at most 4
  starting (the tab he looks at goes first) → the trust question is answered. Rules: `ClaudeResumeSteps` (pure); doing:
  `ClaudeResumeQueue`. EVERY way of resuming goes through the queue.
- **The trust question is read by its two choices and the folder, never by its headline.** Same safety rule: only the folder the
  conversation ran in.
- **Nothing is stuck silently**: ⏳ waiting, ↻ starting, orange ❗ Claude asks something else, red ⚠ did not start. The last rows of the
  screen go to `claude-open-tabs.log` ("resume:" lines): look there first when Claude Code changes a question again.
- One conversation saved in two tabs comes back in ONE tab.
- A test copy (`KINESIN_DATA`) reads `tab-sessions.json` from its own folder. Tested with a stand-in `claude`, and the real 2.1.353
  trust question with its own `CLAUDE_CONFIG_DIR`.
- **Active tab** (`ActiveTabLook`): the only solid one, full colour (white without a colour) with a ring; banner and sidebar.
