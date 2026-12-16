# Handoff 2026-12-16 — vertical tabs + window-aware Bring My Last Tabs

## Asked
- Tabs stacked on the left (Chrome/Arc-like), because 8–10 tabs squeeze the top bar.
- "Bring My Last Tabs": shut the Mac down, reopen, one click, everything back.
- Correction mid-plan: must be WINDOW-aware (2 windows → 2 windows), and plain `~` tabs too.

## Done
- `f5b71910c` restore rebuilds every window, plain tabs included (TabLayoutSnapshot.swift).
- `dcbb14abb` vertical tabs sidebar, grouped by colour, ⌘⇧E toggle.
- Not pushed. Release build pre-checked before ship.

## Decisions
- Keep native NSWindow tabs, hide only their bar: ⌘N, state restore, colourizer all still work.
- Window identity across restarts = tabKey of the window's first tab; when that tab closes,
  remembered tabs follow the new name (remap in `TabLayoutModel.update`).
- Restore forgets what it restored, so a double click never duplicates.

## Open
- E2E on a real app not done (he was working). See STATUS "Check after the first ship".
- Sidebar context menu: add Revive Claude Session + Rename Tab.
- The libtool "failed command ... same member name (ext.o)" lines in the debug zig build: the
  app was produced and contains the new code; treat as warnings unless the release build fails.
