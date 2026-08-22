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

## Risk worth acting on

🔴 **None of this has been pushed.** `origin` (github.com/mahmutsalman/ghostty) still has only the
old `main`; `custom/features` exists on this laptop and nowhere else. A disk failure loses every
commit, and the app can only be rebuilt from this tree.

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
