# Tasks — DERIVED, do not hand-edit

> Regenerated from `plan.md` + ADRs via `/replan-from-here`. At most 3 tasks (rolling-wave).
> Status legend: ☐ todo · ▶ in progress · ☑ done

## Slice 1 — Whole-tab color fill  (Phase 1) — NOT STARTED (planning only)

- ☐ **T-0001 — Stand up the build toolchain.** Install pinned Zig (per `build.zig`) + confirm Xcode builds the
  `macos/` app; do a clean `zig build` + macOS app launch to get a known-good baseline. Record exact versions
  + commands in `CLAUDE.local.md`. *(Gate for everything else — can't verify UI changes without a build.)*
- ☐ **T-0002 — Trace the tab-color render path.** Read `TerminalTabColor.swift` end-to-end + how
  `TitlebarTabsTahoe/VenturaTerminalWindow.swift` consume the color to draw the dot; pinpoint the exact draw
  site to extend dot → whole-tab fill. Write findings as an ADR (Slice-1 entry rationale + chosen approach).
- ☐ **T-0003 — Implement whole-tab fill (Tahoe path first).** Tint the full tab background with the selected
  `TerminalTabColor` on the macOS 26+ (Tahoe) window style, behind a small feature flag; verify visually;
  atomic commit. (Ventura path follows as next regen.)

> Reminder: when Slice 1 lands (or T-0002 reveals a wrong assumption), run `/replan-from-here` — don't
> hand-edit this file.
