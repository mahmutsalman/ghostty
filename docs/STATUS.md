# STATUS — Ghostty Custom Fork

_Rewritten by `/checkpoint`. Read by `/where-am-i`._

**Last updated:** 2026-06-25 (Day 0 — project initialized, planning only)

## Where we are
Day 0 complete. Forked `ghostty-org/ghostty` → `mahmutsalman/ghostty`, cloned to
`EfficiencApps3/ghostty`. Repo architecture scanned and mapped into `design.md`. Adaptive Project
Execution methodology activated for this project. Plan written: 4 phases, Phase 1 (Color & Visual
Polish) sliced into 4. **No code written yet — Mahmut explicitly deferred implementation.**

## Next concrete action
**T-0001** — stand up the build toolchain (pinned Zig + Xcode), get a known-good `zig build` + macOS app
launch, record versions/commands in `CLAUDE.local.md`. Then T-0002 (trace tab-color render path) → T-0003
(whole-tab fill). Run `/where-am-i` at the start of that session.

## Recent decisions
- Adaptive Project Execution (Claude-writes-the-code variant), chosen over Adaptive Build, because the
  Zig/Swift codebase is new to Mahmut and fastest path to working features is Claude implementing + Mahmut
  reviewing. (2026-06-25)
- Phase 1 = color/visual first (low risk, high daily value, learns the codebase) before the harder
  navigation (Phase 2) and multi-project workspace (Phase 3).
- macOS-first; keep the diff upstream-syncable (additive over invasive).

## Open questions
- ProjectsCycle + ThinkCanvas exact hex palettes — locate repos, extract (Slice 4).
- macOS `NSTabBar` customization limits for font/size/whole-tab fill (Tahoe vs Ventura).
- Is `toggle_tab_overview` implemented on macOS or GTK-only? (Phase 2 build-vs-extend.)
- "Project" as a persisted first-class concept vs ephemeral overview grouping (Phase 3).

## Notes
- Remotes: `origin` = `mahmutsalman/ghostty`, `upstream` = `ghostty-org/ghostty`. Sync upstream with
  `git fetch upstream && git merge upstream/main` (or rebase customizations).
- Planning docs (`docs/`, `CLAUDE.md`) are currently **untracked / uncommitted** — commit when ready,
  ideally on a `custom/*` branch to keep `main` clean for upstream sync.
