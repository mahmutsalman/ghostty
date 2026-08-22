# ADR-0003 — Per-tab background image via `ghostty_surface_update_config`

**Status**: Accepted (validated by spike, 2026-08-22)
**Supersedes**: the fallback decision recorded in `docs/handoff/2026-06-26.md`

## Context

Session images need to render as a subtle watermark behind the terminal text of *one tab*, so ten
Claude Code sessions can be told apart at a glance.

The 2026-06-26 session investigated a real per-surface background, concluded "no C API exists", and
fell back to a Swift view-layer colour tint (`SurfaceTintOverlayView`). **That conclusion was wrong,
or has been overtaken by upstream.** Ghostty 1.2+ ships a GPU background-image renderer, and
`ghostty_surface_update_config` has existed all along.

## Decision

Render the watermark with Ghostty's own `background-image` renderer, driven per-tab from Swift:

1. Write a tiny per-tab overlay config file holding only the `background-image*` keys.
2. Load it through `ghostty_config_load_file` **last** — after the default files, CLI args and
   recursive `config-file` includes — so its keys win.
3. Push the resulting surface-only config with `ghostty_surface_update_config` to every surface in
   that tab, then free it.

`Ghostty.Config.loadConfig(at:finalize:)` gains one optional `overlay: String?` parameter. That is
the entire upstream-file change on the config side. **No Zig changes. No renderer changes.**

## Alternatives rejected

- **Swift `NSImageView` overlay** (the 2026-06-26 fallback). Sits *above* the Metal view, so it
  washes the glyphs instead of sitting behind them. Kept only as a documented escape hatch.
- **A new `ghostty_surface_set_background_image` export** in `src/apprt/embedded.zig`. Would break
  the fork's zero-`src/`-changes property for no benefit, since the generic API already works.

## Evidence — spike on branch `spike/session-image`, 2026-08-22

Driven by a trigger file rather than a keystroke (see Consequences). Every question answered by
looking at real pixels in a real window, not at logs:

| Question | Result |
|---|---|
| Does a background image render at all on this machine (Xcode 26.3 / macOS 26 / Metal)? | ✅ verified first, with a plain CLI `--background-image` before writing any code |
| Does it apply **live**, without restarting the app? | ✅ |
| Can the image be **swapped** live (A → B)? | ✅ |
| Can it be **cleared** live (→ no image)? | ✅ back to a plain background |
| Do two tabs **in the same process** hold different images independently? | ✅ targeting tab 0 left tab 1 visually untouched |
| Does the config survive being freed right after the call? | ✅ no crash; matches the existing `reloadConfig(surface:)` comment |

Not yet tested: whether an app-level config reload wipes the overlay. `ghostty_app_update_config`
re-applies the app config to every surface, so assume it does and re-apply after
`.ghosttyConfigDidChange` where `object == nil`.

## Consequences

- ⚠️ **Do not call this on a hot path.** `Path.equal` is `std.meta.eql`, which compares slice
  *pointers*, not contents — so `bg_image_changed` in `renderer/generic.zig:changeConfig` is
  effectively always true and every apply costs a file read + PNG decode + GPU upload. Memoize on
  `TerminalWindow` and bypass only with an explicit `force`.
- Upstream warns background images are duplicated in VRAM per terminal. Downscale on ingest.
- 🔴 **Never drive this build with keystroke or menu automation.** This machine runs three processes
  named `ghostty` — production, `/Applications/Ghostty Dev.app`, and the build under test — and two
  of them share the bundle id `com.mitchellh.ghostty.debug`. During the spike, System Events'
  `every process whose unix id is N` **silently resolved to the wrong process** and a menu click
  landed in a live 3-day-old session. `open -n <path>` was likewise redirected by LaunchServices to
  the same-bundle-id app in `/Applications`. Drive test builds by **trigger file**, and launch them
  by **direct executable path**.
- 🔴 **Never `zig build` while a build from `zig-out` is running.** Overwriting an ad-hoc-signed
  bundle under a live process invalidates its code pages and macOS SIGKILLs it
  (`CODESIGNING / Invalid Page`). Copy the bundle to a run path first — the same rule KinesinReef
  already has as "never build over running app".
