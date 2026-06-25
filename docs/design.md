# Ghostty Custom Fork — Design

> Stable design narrative. Hand-written, long-lived. Cross-referenced from `plan.md`.
> This is Mahmut's personal fork of `ghostty-org/ghostty` (`origin = mahmutsalman/ghostty`,
> `upstream = ghostty-org/ghostty`). Goal: add color/visual + navigation/workspace features
> on top of upstream, kept syncable with upstream `main`.

## Vision

Turn Ghostty into a **color-coded, multi-project terminal cockpit**. Each terminal/tab carries a
project identity expressed as color (reusing the palettes already used in **ProjectsCycle** (VS Code
extension) and **ThinkCanvas**), tabs are larger and more legible, navigation between tabs/projects is
keyboard-fast, and a dedicated overview lets Mahmut see all terminals — grouped by project, collapsible
— and jump between them seamlessly. Chosen Ghostty specifically because it is fast and **low-RAM**.

## Why this fork exists (and why Ghostty)

- Ghostty is GPU-accelerated, native, and uses a **small amount of RAM** — the deciding factor for
  running many project terminals at once.
- It already has a per-tab *color dot* and *rename tab* — a foundation to build the richer color and
  workspace features on, rather than starting from zero.
- Public fork on `mahmutsalman/ghostty` doubles as a portfolio piece.

## Stack & architecture (verified by repo scan 2026-06-25)

| Layer | Language | Where |
|---|---|---|
| Terminal core (parsing, renderer, PTY, config, keybinds, surface model) | **Zig** | `src/` (~2000 files), `build.zig` |
| macOS app (windows, tabs, menus, tab color UI) | **Swift** (AppKit/SwiftUI) | `macos/Sources/` (160+ files), Xcode project under `macos/` |
| Linux/FreeBSD app | Zig + GTK/Adwaita | `src/apprt/gtk/` |

Mahmut is on **macOS**, so most visual/UI work lands in the **Swift `macos/` app**; config keys and
keybind/action plumbing land in the **Zig core** (`src/config/Config.zig`, `src/input/Binding.zig`,
`src/apprt/action.zig`). New languages for Mahmut (Java/C# dev) — Claude writes the implementation
(Adaptive Project Execution), Mahmut reviews.

## Feature map — where each idea hooks in (verified file paths)

All paths relative to repo root.

### Color & visual
- **Per-tab color (the dot today → whole-tab fill goal)** — `macos/Sources/Features/Terminal/TerminalTabColor.swift`
  (enum of 10 colors: none/blue/purple/pink/red/orange/yellow/green/teal/graphite + SwiftUI swatch picker
  `TabColorMenuView`/`TabColorSwatch`, 18×18pt circles). **macOS-only, UI-layer — no Zig backend today.**
- **Tab bar appearance (font size, tab width/height)** — `macos/Sources/Features/Terminal/Window Styles/`:
  `TitlebarTabsTahoeTerminalWindow.swift` (macOS 26+ native `NSTabBar`), `TitlebarTabsVenturaTerminalWindow.swift`
  (macOS 12–25), `TransparentTitlebarTerminalWindow.swift` (superclass). Tabs use native macOS rendering;
  bigger font/tabs = customizing/overriding the `NSTabBar` presentation here.
- **Tab rename (exists)** — `macos/Sources/Helpers/TabTitleEditor.swift` (double-click → inline `NSTextField`).
- **Terminal background color (per-terminal goal)** — config key `background` at `src/config/Config.zig:597`
  (`Color{r,g,b}`); rendered via `src/renderer/generic.zig:620` (`config.background.toTerminalRGB()`) →
  Metal (`src/renderer/Metal.zig`). Per-*terminal* (per-surface) override is the new work; surface model is
  `src/Surface.zig` (holds `config: DerivedConfig`).

### Navigation & shortcuts
- **Keybinds + actions** — action union `src/apprt/action.zig` already has `goto_tab: GotoTab`,
  `move_tab: MoveTab`, `new_tab`, `close_tab`, **`toggle_tab_overview`**, `goto_window`. Binding parser
  `src/input/Binding.zig`; defaults in `src/config/Config.zig` `Keybinds.init()` (~line 6431). Config syntax
  `keybind=ctrl+a=new_tab`. → Tab-switch shortcuts largely = configuring/exposing existing actions.
- **Tab overview / grid view** — `toggle_tab_overview` action already exists (GTK has an implementation;
  macOS grid is the gap to build). Hook: iterate `window.tabbedWindows` + per-window
  `BaseTerminalController.surfaceTree` (`macos/Sources/Features/Terminal/BaseTerminalController.swift`).

### Multi-project workspace (the big one)
- **No central tab/project registry in Zig core** — tabs are owned by the apprt (UI). Surface model
  `src/Surface.zig` (one pane); macOS split tree `BaseTerminalController.surfaceTree: SplitTree<SurfaceView>`.
  A "project" grouping is a **new UI-layer concept** layered over windows/tabs/surfaces in `macos/`.

## Color palette sources (to extract)
- **ProjectsCycle** — VS Code extension; has a project-color palette. *Need to locate repo + pull hex values.*
- **ThinkCanvas** — board colors. See user memory `reference_thinkcanvas_project.md`; source path there.
- Goal: a single shared named palette reused across tab color, tab-bar fill, and per-terminal background,
  so a project's color is consistent everywhere. Captured as Slice in `plan.md` (Phase 1).

## Scope / non-goals (for now)
- macOS first. GTK/Linux parity is a nice-to-have, not a blocker.
- Keep changes **syncable with upstream** — prefer additive config keys + new files over rewriting upstream
  internals where possible; isolate customizations.
- Not rewriting the renderer or core terminal engine.

## Open questions
- Exact ProjectsCycle + ThinkCanvas hex palettes (locate + extract).
- macOS native `NSTabBar` customization limits — how far can tab font/size/whole-tab-fill be pushed without
  fighting the OS? (Tahoe vs Ventura window styles differ.)
- Does `toggle_tab_overview` have any macOS implementation today, or is it GTK-only? (Determines build vs extend.)
- "Project" as a first-class persisted concept vs. an ephemeral grouping in the overview only.
- Build toolchain: Zig version pinned by `build.zig` + Xcode for the macOS app — set up in `CLAUDE.local.md`
  before first implementation session.

## House rules
- macOS-first. Additive over invasive. Keep upstream-syncable.
- Conventional Commits. Atomic commits. Feature-flag unfinished work; commit to `main` (or a thin
  `custom/*` branch) rather than long-lived branches.
- `tasks.md` is derived — never hand-edit; regenerate via `/replan-from-here`.
