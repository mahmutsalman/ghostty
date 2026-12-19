# 2026-12-19 — Tab banner and the two lines

## Decisions (his)
- The banner replaces the sidebar; `⌘⇧E` goes back. Wraps to 2 rows. Card: Recent / Most used / ⭐. Favourites first.
- Not wanted: dragging the lines, tab groups.

## Rules worth knowing
- A tab counts as used after 0.5 s in front, or at once when a line, the card or the banner chose it.
- "Most used" scores visits of 2 s and more, so it starts empty.
- Stars: conversations live in `ClaudeFavorites`; plain tabs in `tab-use.json` (`plainStars`). When `claude` starts in a
  plain tab, its history and star move to the conversation (`TabUseStore.currentKey`).
- The lines do nothing while a window shows a question, a mouse button is down, or Ghostty is not the active app.

## How it was tested
A copy of the app (own bundle id, `KINESIN_DATA`, `--config-default-files=false --config-file=…`), driven with the real mouse and
AX by process id. Pure rules ran in a scratch Swift package: `xcodebuild test` hosts the real app and writes his real files.
- Blue 10/10, orange 12/12, slowest 120 ms; typing landed in the shown tab 22/22.
- "Close Tab?" stays; ✕ asks; splits; second window; full screen; 1/5/14/25 tabs; restart + Bring My Last Tabs with colours and a star.
- Sabotages that went red: touch state per tab (1/10), no half-second rule, no question check.

## Mistakes on the way
- The question check was green WITH its rule off: it touched blue and then orange, which lands on the same tab. Check after each touch.
- Clicking a card row did nothing: "mouse button down" closed the card before the click ended.
- Two leftover test copies overwrote the shared test data. `e2e | head` kills the driver, not the app.

## Not tested
- A real `claude` tab in the copy (never started there): star/colour by conversation, and reopening a closed ⭐ from the card.

## With WindowDeck ("show only" on)
WindowDeck raised the old tab again about once in 40 switches: it compared an older window list with the live order.
Fixed in WindowDeck (commit "Never undo a tab switch"); it works only once that version is INSTALLED.
To check afterwards: two windows of one app, a new tab in the second one brought the first one forward (3 of 3).
