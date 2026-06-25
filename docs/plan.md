# Ghostty Custom Fork — Plan

Full design + architecture: see `design.md`. This file = vision + phases + slices (Layers 1–3).
`tasks.md` (Layer 4) is **derived** from this + ADRs + postmortems — never hand-edit it.

## Vision (Layer 1)

A color-coded, multi-project terminal cockpit built on Ghostty's low-RAM core: every tab/terminal
carries a project color (shared with ProjectsCycle + ThinkCanvas palettes), tabs are bigger and more
legible, navigation is keyboard-fast, and a dedicated overview shows all terminals grouped by project,
collapsible, with seamless switching.

## Phases (Layer 2)

### Phase 1 — Color & Visual Polish  *(MVP — start here)*
Mostly macOS Swift UI + a couple of additive Zig config keys. Low risk, high daily-value, learns the codebase.
Make tab color fill the whole tab, enlarge tab font + tabs, add per-terminal background color, and unify
on the shared ProjectsCycle/ThinkCanvas palette.

### Phase 2 — Navigation & Shortcuts
Keyboard shortcuts to switch tabs (mostly configuring existing `goto_tab`/`move_tab` actions) and a
**grid "all tabs" overview** (square-by-square), building/extending the existing `toggle_tab_overview` action
on macOS.

### Phase 3 — Multi-Project Workspace  *(the big one)*
A "project" grouping over windows/tabs/surfaces: a collapsed multi-project panel where each project's
terminals sit collapsed, expand to pick a terminal/project, and switch seamlessly. New UI-layer concept.

### Phase 4 — Polish, persistence & upstream-sync hygiene  *(rough)*
Persist project/color assignments across restarts; settle config-key naming; document; keep diff
upstream-syncable. (Stays at milestone level until Phases 1–3 surface the real shape.)

## Slices (Layer 3)

### Phase 1 slices

**Slice 1 — Whole-tab color fill**
- Outcome: choosing a tab color tints the **entire tab** (and/or tab-bar segment), not just the right-side dot.
- Touches: `macos/Sources/Features/Terminal/TerminalTabColor.swift`, `.../Window Styles/TitlebarTabs*TerminalWindow.swift`.
- Exit: pick a color from the existing context menu → whole tab shows that color in both Tahoe + Ventura window styles; uncolored tabs unchanged.

**Slice 2 — Bigger tab font + bigger tabs**
- Outcome: tab title font is larger and tabs are taller/wider for legibility.
- Touches: `.../Window Styles/TitlebarTabs*TerminalWindow.swift` (NSTabBar presentation).
- Exit: tabs visibly larger with readable bigger font; layout stable; no clipping of close button / color.

**Slice 3 — Per-terminal background color**
- Outcome: an individual terminal/surface can have its own background color (so a project's terminal is recognizable by its bg).
- Touches: `src/config/Config.zig` (additive key, e.g. per-surface override path), `src/Surface.zig` (DerivedConfig), `src/renderer/generic.zig`; macOS hook to set it per surface.
- Exit: one terminal shows a custom bg color independent of the global `background`; others unaffected; survives within session.

**Slice 4 — Shared project palette (ProjectsCycle + ThinkCanvas)**
- Outcome: a single named palette (the ProjectsCycle/ThinkCanvas colors) drives tab color + tab-bar fill + per-terminal bg consistently.
- Touches: extract hex from ProjectsCycle (VS Code ext) + ThinkCanvas; add palette to `TerminalTabColor.swift` (and/or a config theme); wire Slices 1 & 3 to it.
- Exit: assigning a project color applies the same hue to tab + background from one source of truth.

### Phase 2 slices (sketch — detail when Phase 1 lands)
- Slice 5 — Tab-switch keybinds (expose/configure `goto_tab` cmd+1..9, next/prev tab; document in config).
- Slice 6 — macOS grid "all tabs" overview (square-by-square; build/extend `toggle_tab_overview`).

### Phase 3 slices (sketch)
- Slice 7 — "Project" grouping model over tabs/surfaces.
- Slice 8 — Collapsed multi-project panel (per-project collapsed terminals, expand to pick).
- Slice 9 — Seamless project↔project switching.

## Current focus
**Phase 1 → Slice 1 (whole-tab color fill).** Not started — planning only (2026-06-25). First implementation
session: set up build toolchain (`CLAUDE.local.md`), then run `/where-am-i`, then begin Slice 1.
