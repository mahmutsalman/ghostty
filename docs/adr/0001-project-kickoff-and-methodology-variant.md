# ADR 0001 — Project kickoff: fork strategy, methodology variant, phase ordering

- **Status:** accepted
- **Date:** 2026-06-25

## Context
Mahmut forked `ghostty-org/ghostty` → `mahmutsalman/ghostty`, cloned into `EfficiencApps3/ghostty`,
to add personal color/visual + navigation/workspace features (also a portfolio piece). Ghostty was
chosen specifically for its **low RAM** use, enabling many project terminals at once. The codebase is
Zig (core) + Swift/AppKit (macOS app) — both new to Mahmut (a Java/C# dev). He wants the work captured
as a project plan + memory and the Adaptive Project Execution methodology activated, but **no
implementation yet** in this session.

## Decision
1. **Methodology variant: Adaptive Project Execution (Claude writes the code)**, not Adaptive Build
   (you-type-it). Reason: the Zig/Swift codebase is unfamiliar; fastest path to working features is
   Claude implementing + Mahmut reviewing. (Mahmut chose this explicitly when asked.)
2. **Phase ordering: Color & Visual first (Phase 1)**, then Navigation & Shortcuts (Phase 2), then
   Multi-Project Workspace (Phase 3), then Polish/persistence (Phase 4). Rationale: color/visual work
   is lowest-risk, highest daily value, and teaches the codebase before the harder workspace feature.
3. **macOS-first**, keep the diff **upstream-syncable** (additive config keys + new files over rewriting
   upstream internals). Leave upstream `CLAUDE.md`→`AGENTS.md` untouched; personal context in gitignored
   `CLAUDE.local.md`.
4. First Phase-1 slice = **whole-tab color fill** (extend the existing per-tab color dot).

## Consequences
- `tasks.md` seeded with Slice 1's first 3 tasks; T-0001 (build toolchain) gates all implementation.
- Customizations may live on a `custom/*` branch to keep `main` syncable with upstream.
- Palette unification (ProjectsCycle + ThinkCanvas hex) deferred to Slice 4 — open question: locate
  those palettes. Tracked in `STATUS.md` open questions.
- Revisit this ADR if the variant choice changes (e.g. Mahmut decides to hand-type a slice → that's an
  Adaptive Build moment, independent flag).
