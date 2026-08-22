# ADR 0002 — Viewer/broadcaster active-tab color via the ProjectTwitch file bridge

- **Status:** accepted
- **Date:** 2026-06-26

## Context
ProjectTwitch already lets Twitch subs/VIPs recolor the streamer's apps live with a `!color <name|#hex>`
chat command. The daemon resolves a name to a hex and atomically writes a tiny `stream-color.json`
into each app's watched folder (the ProjectCycle VS Code extension + the ThinkCanvas Electron app).
Neither app has a network listener — they just watch a file. Mahmut asked to make this custom Ghostty
fork a third consumer so the active terminal tab recolors too, and to also drive it from his broadcaster
**control panel** (`control.py` on `127.0.0.1:8765`).

## Decision
Reuse the existing **file-bridge** pattern rather than adding any network/IPC surface to Ghostty.
- **Ghostty (consumer):** new `StreamColorBridge` polls `~/Library/Application Support/Ghostty/stream-color.json`
  every 1s (the daemon writes atomically via tmp+rename, which breaks fd-level watches), acts only when the
  `ts` changes, maps the incoming hex to the 18-color palette (exact match, else nearest by sRGB distance),
  applies it to the key/main terminal window's `tabColor`, and honors `{reset:true}` and optional
  `durationMs` auto-revert. Started from `AppDelegate.applicationDidFinishLaunching`.
- **ProjectTwitch daemon (producer):** add `GHOSTTY_BRIDGE_FILE` to `COLOR_BRIDGE_FILES` (one block) so
  `!color` writes Ghostty's bridge alongside VS Code + ThinkCanvas.
- **Control panel (producer):** new `POST /color/set` endpoint + `_write_color_bridges()` writes all three
  bridge files; a new "App Color — live" card in `control.html` (18 ProjectsCycle swatches + custom + reset).

Payload (shared): `{"hex","name","user","reset":false,"durationMs":null,"ts"}` or `{"reset":true,"user","ts"}`.

## Consequences
- Three independent triggers now set the active-tab color: viewer `!color`, the control-panel swatches, and
  the existing right-click tab menu (Phase 1). All converge on `TerminalWindow.tabColor`, which already
  repaints the tab fill (Slice 1) + terminal tint (Slice 3).
- No new attack surface in Ghostty: read-only file polling, 1s latency (fine for stream interactions).
- Bridge files are ephemeral signals, gitignored by nature (never committed); the code lives in git.
- Daemon + control panel are launchd services — code changes require a restart to load (done 2026-06-26).
- Only the **dev build** carries the watcher today; using it live means running our build, not prod Ghostty.
- ProjectTwitch changes were committed surgically (commit 4519091) to avoid sweeping in unrelated WIP that
  already existed in those files.
- This is **new scope beyond Phase 1** (the color/visual phase). Recorded in `plan.md` as Phase 2 → Slice 5.
