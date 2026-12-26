# Evidence for K27: show the missing warning icons

Date: 2026-12-26. The code of this change, on macOS, with Chromium through Playwright. The server had
its own port, its own database, and synthetic data. It read no repository and no tracker.

## Before the change

The new tests failed. The test of all names found the five places with `lucide-circle-alert` and
`lucide-triangle-alert`, in three files, and no other name. The tests of the five warnings also failed.

## The pages

Each warning was open at 375 and at 1280 pixels, in light and in dark mode: 20 looks. Each time, the icon
had a size above 0, its picture from the stylesheet, and the color of its text. The console had no error,
and no page loaded anything from another server.

| Picture | What it shows |
|---|---|
| [flash-1280-light](flash-1280-light.png) | The message of an error |
| [config-375-dark](config-375-dark.png) | An error in `koba.json` |
| [run-1280-dark](run-1280-dark.png) | The error of a run |
| [publish-375-light](publish-375-light.png) | The error before a report goes out. Nothing was sent |
| [check-first-1280-light](check-first-1280-light.png) | "check first" on the Tickets page |

## Found, and not changed

At 375 pixels, the question before a publication makes the page 448 pixels wide, because its three buttons
stay in one line. The width is the same with the old icon name and without the warning, so this change
does not cause it.

## The temporary test databases

Date: 2026-12-26, on commit `b8fec85`, which is on `origin/main` at `9d2e2b5`. The files of the pages and of
the icons are the same as at the looks above, so the looks were not repeated.

| Check | Result |
|---|---|
| The icon tests and the three page tests | 34 tests, 0 failures |
| `mise run checks:test` | 651 tests, 0 failures |
| `mise run verify` in two checkouts at the same time | Both passed, with 651 tests each and 0 failures. Four databases `koba_test_verify_*` were there during the runs |
| `scripts/test_half.sh` with a test that fails, in a temporary copy | Status 2 for the half with this test, and status 0 for the other half |
| `mix precommit --partitions 3`, three parts at the same time | 651 tests in total, 0 failures |

After the runs, the list of the databases was the same as before. No new database stayed.

Limit: two runs of `mise run verify` in one worktree at the same time fail. The databases are separate, but the
tests of both runs use the same `tmp/` folder. Use one worktree for each run.
