# K38: notes

Step 7, 2026-12-28. Spec: [K38](../../docs/specs/k38-open-the-tab-of-a-step.md). All data is invented.

## The tests

The new tests ran first against the old code. At least 22 tests failed, because the functions and the buttons were
not there. The results after the change are in [Commands](#commands).

One test found a real defect in the new code: an answer of Rex without a list of tabs stopped the read with an error.
Now it is "not known", and the steps have no button.

## K38-AC15: the page in a real browser

Chromium 139 (headless) opened a run at step 16. Step 16 had two tries, the tab of step 15 was closed, and steps 12, 13,
and 14 had an open tab.
Koba ran in the test environment, with the database `koba_test_gh76`, port 4276, an own home folder, and
`KOBA_SESSION_PREFIX` as `test-`. A script checked that `rex` and `open` were the false programs before the start. The
development environment always uses `koba_dev`, so the look did not use it.

| Check | 1280 pixels | 375 pixels |
|---|---|---|
| Buttons of the steps | 12, 13, 14, and "16 Release (2)". Not 15 | The same |
| Tab and Enter on "works now" | "The Rex app shows 16 Release (2)" | The same |
| Tab and Enter on the button of step 13 | "The Rex app shows 13 On main" | The same |
| Tab and Enter on "Open in the Rex app" | "The Rex app shows 16 Release (2)" | The same |
| Tab and Enter on the button of step 16, with a closed tab | "The tab 16 Release (2) is closed. The Rex app shows the session of the ticket." The button went away, and the focus went to "Open in the Rex app" | The same |
| `scrollWidth` and `clientWidth` | 1280 and 1280 | 375 and 375 |
| Errors in the console | None | None |

Each press sent these commands to the false programs, in this order: `client ls`, `block focus`, `session.select`,
`open`, and then one `window ls`. The button of step 13 focused `block:t2`, and each other one `block:t6`.

- The step that works: [1280](ticket-1280.png), [375](ticket-375.png)
- The closed tab: [1280](closed-tab-1280.png), [375](closed-tab-375.png)

## Commands

- `mix precommit`, with an own database: status 0, 1,052 tests, 0 failures.
- `mix test test/koba_web/live/rex_tabs_live_test.exs`, five more times: 16 tests, 0 failures each time.
- `mise run verify:assets`: the stylesheet and the script were built.
- `mise run verify` did not run in step 7. Step 9 runs it.

## Corrections after the review

Step 11 corrected the two findings of step 10. Each test is in `test/koba_web/live/rex_tabs_live_test.exs`.

- A terminal that asks, together with an open question, gave two buttons with the ID `open-in-rex`. Now only the callout
  has it. The new test failed before the correction. No code makes this state for a run with steps today.
- The read of the open tabs at the end of the run had no test. The new test presses "Stop the agent". Without
  `run.finished_at` in `tabs_key/2`, it fails.

The pictures and the look in the browser are from step 7. This correction does not change the pages that they show.

## Not tested

- The real `rex block focus` and its error text for a closed tab. Koba looks for `not found` in this text. With another
  text, the page shows the error of Rex, and it selects no session. The owner sees this at the first click on a closed
  tab.
- A real Rex on another computer.
