# Status — Ghostty Custom Fork

**Last updated**: 2026-06-26 03:11
**Current phase**: Phase 1 (Color & Visual Polish) — COMPLETE
**Current slice**: between phases — next is Phase 2 (Navigation & Shortcuts)

---

## Last Completed Task
Stream color integration shipped (out of band): Ghostty's active tab recolors from the ProjectTwitch
`!color` command + the broadcaster control panel, via the shared `stream-color.json` file bridge. All of
Phase 1's 4 color/visual slices are also done and verified by the user.

## Next Concrete Action
Start Phase 2: run `/replan-from-here` to derive Slice 5's first tasks (tab-switch keyboard shortcuts —
mostly exposing/configuring the existing `goto_tab`/`move_tab` actions, then the macOS grid "all tabs"
overview built on the existing `toggle_tab_overview` action).

## Active Blockers
- none

## Open Questions
- Only the dev build carries the StreamColorBridge watcher; using it live on stream means running our
  build instead of prod Ghostty. Decide whether to replace prod or keep dev-only.
- ProjectsCycle is the live palette; keep ThinkCanvas as a second selectable set, or leave as-is? (deferred)
- Phase 2: is `toggle_tab_overview` implemented on macOS or GTK-only? (build-vs-extend)

## Recent Decisions (last 3)
- ADR-0002 — Viewer/broadcaster active-tab color via the ProjectTwitch file bridge
- ADR-0001 — Project kickoff: fork strategy, methodology variant (Claude-writes-code), phase ordering

## Build / run notes
- Toolchain: Zig 0.15.2 (`~/.local/bin/zig`) + Xcode 26.3 + Metal Toolchain. `zig build` → `zig-out/Ghostty.app`.
- Dev build bundle id is `com.mitchellh.ghostty.debug` (coexists with prod `com.mitchellh.ghostty`).
- Relaunch dev ONLY by unique path: `pkill -9 -f "EfficiencApps3/ghostty/zig-out/Ghostty.app"` then
  `open -n zig-out/Ghostty.app`. Never script keystrokes to "Ghostty" by name (ambiguous with prod).
- All Phase-1 + stream work committed on branch `custom/features`; nothing pushed yet.
