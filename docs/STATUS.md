# Status — Ghostty Kinesin (custom fork)

**Last updated**: 2026-08-22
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

## Shortcuts (all verified live, not assumed)

| | |
|---|---|
| `⌘⇧←` / `⌘⇧→` | previous / next tab — **added by config**, because the built-in `⌘⇧[` / `⌘⇧]` are dead on Turkish-QWERTY-PC |
| `⌃Tab` / `⌃⇧Tab` | same, built in |
| `⌘B` / `⌘⇧B` | previous / next image for this tab |
| `⌘⇧O`, `⌘V` | the grid, and paste an image onto the selected card |

🔴 Two rules learned the hard way: **shortcuts must be ⌘-based menu items** (Ghostty gives Tab and
arrows to the terminal surface before any window handler sees them — ⌥Tab was built, never fired,
and was removed), and **never bind punctuation** on this machine's keyboard layout.

## Config it depends on

`~/Library/Application Support/com.mitchellh.ghostty/config`:
```
window-save-state = always      # REQUIRED: the default only saves state on a forced quit
font-size = 16                  # stock 13 + three Cmd-+ presses
keybind = super+shift+left=previous_tab
keybind = super+shift+right=next_tab
```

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

- ADR-0004 — the app never deletes a session image
- ADR-0003 — per-tab background image via `ghostty_surface_update_config`, no Zig changes
- ADR-0002 — active-tab colour via the ProjectTwitch file bridge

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
- Per-tab Claude session resume. Researched, not built: Claude keys transcripts by *launch*
  directory, and 167 of Mahmut's sessions sit in two buckets (`~`, `…/Projects`), so `--continue`
  is ambiguous. He is changing habit to `cd <project>` first, which removes the need. Revisit only
  if picking from `claude --resume` still annoys.
- Watermark opacity slider (`SessionImageOpacity` default, currently 0.15).
- The 10% project-colour wash now competes with the image; consider dialling to 0.
