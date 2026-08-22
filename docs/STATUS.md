# Status — Ghostty Custom Fork

**Last updated**: 2026-08-22
**Current phase**: Session images — built and verified. Production install is the only step left.

---

## What now works

Each tab holds several images and shows one — as the hero of its ⌘⇧O card, and as a subtle
watermark behind that tab's terminal text. Paste with ⌘V, switch with a click on the thumbnail
strip or ⌥←/⌥→.

Verified by operating the real app, not by reading logs:

| | |
|---|---|
| Paste writes sidecars + JSON | ✅ full PNG + 320px thumb, schema migrated 2→3 |
| Image-first card, thumbnail strip | ✅ active thumbnail outlined in the project colour |
| Watermark behind terminal text | ✅ 15%, `cover`, text fully readable |
| Per-tab isolation | ✅ targeting one tab leaves the other visually untouched |
| Live swap and live clear | ✅ no restart |
| ⌥←/⌥→ cycles | ✅ card and watermark follow together |
| Survives ⌘Q + relaunch | ✅ **only with `window-save-state = always`** — see below |
| Old text note preserved | ✅ `"this is a test"` still there after the schema bump |
| Nothing auto-deleted | ✅ attachment file count non-decreasing across quit |

## 🔴 window-save-state

Ghostty's default is `default`, which on macOS **only saves window state when the app is forcibly
terminated**. On a normal ⌘Q nothing is saved, so every tab returns with a fresh `projectNoteID`
and loses its image. Measured both ways on 2026-08-22.

`~/Library/Application Support/com.mitchellh.ghostty/config` was created with
`window-save-state = always`. There was no config file before this. (The 0-byte `config.ghostty`
sitting next to it has the wrong name and has never been read.)

This is what his 2026-07-20 note listed as "unverified: ⌘Q→relaunch restore of notes". It did not
work, and now it does.

## Toolchain moved

Upstream now requires **Zig 0.16.0** (`build.zig.zon`). Installed at `~/.local/zig-0.16.0`;
`~/.local/bin/zig` still points at 0.15.2, so build with an explicit PATH. Details in
`CLAUDE.local.md`.

## Next concrete action

Run `bin/sign-and-install --install`. It is deliberately opt-in: installing quits every Ghostty —
**which kills every running Claude Code session** — and the change of signing identity orphans all
of `com.mitchellh.ghostty`'s TCC grants, needing a one-time re-grant of roughly a dozen
permissions. Do it at a real stopping point, never mid-stream. `bin/live-status` first.

## Open

- Notarization skipped. A locally built app carries no quarantine flag so Gatekeeper never gates
  it, but `spctl -a` reports "rejected — Unnotarized Developer ID". Cosmetic unless the app is ever
  distributed.
- The 10% project-colour wash over the terminal (`SurfaceTintOverlayView.tintAlpha`) now competes
  with the watermark. Not yet dialled down — worth doing once he has lived with real screenshots.
- Opacity/fit are stored in `UserDefaults` (`SessionImageOpacity`, `SessionImageFit`) and read on
  every apply, but there is no UI slider yet.
- VRAM not measured with many tabs carrying images. Cap is 1600px; watch it past six tabs.

## Recent decisions

- ADR-0004 — the app never deletes a session image
- ADR-0003 — per-tab background image via `ghostty_surface_update_config` (no Zig changes)
- ADR-0002 — viewer/broadcaster active-tab colour via the ProjectTwitch file bridge
