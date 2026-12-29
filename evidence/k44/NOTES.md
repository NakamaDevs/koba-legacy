# K44: notes

Date: 2026-12-28. Spec: [K44](../../docs/specs/k44-keep-the-board-current.md). Plan: [PLAN.md](PLAN.md). All data in the
pictures is invented.

## The page

Chromium 139 (headless) opened the page of a board at 1280 and at 375 pixels, in dark mode. Koba ran from this checkout on
port 4998, with its own `HOME`, workspace, `koba.json`, database `koba_look_gh98`, and session prefix `test-`. All requests of
the task went to a false GitHub in the memory of this Koba. Another read of Koba, the count of the repositories, asked the
real GitHub with an invented token, and GitHub refused it (HTTP 401). No request could change something.

| Check | Result |
|---|---|
| A box, a value, "Change", "Do the rest", "Take back", and "Accept the rules" with the keyboard only | All work |
| GitHub stops at the second change, then "Do the rest" | 1 changed and 4 not, then 5 changed |
| "Take back" | All 5 fields have their value of before |
| `scrollWidth` and `clientWidth` in each picture | 1280 and 1280, 375 and 375 |
| 200 items with 262 rows | The page opens in 0.5 seconds, and a click needs 0.12 seconds |
| Errors in the console | None |

- The preview: [1280](preview-1280.png), [375](preview-375.png)
- A run that stopped: [1280](stopped-1280.png), [375](stopped-375.png)
- The same run after "Do the rest": [1280](done-1280.png), [375](done-375.png)
- The draft of the rules: [1280](draft-1280.png), [375](draft-375.png)

The look found two errors, and both are corrected: a click on "Change" did nothing, and the error of a stopped run was there
two times.

## The model with Atode

The real model gives the milestone of the owner for 36 of 45 items, and not for all. All 15 sure values are right.
[atode.md](atode.md) has all 45 values and each difference.

## The tests

`mix precommit` with its own test database: 1,182 tests, 0 failures. 89 of them are the tests of this change and the two
files that it adds to.

## After the review

The review found 7 points, and all are corrected. 6 of them have new tests, and these tests failed before the correction. The
seventh removed a field that Koba read from GitHub and did not use. The pictures are from before these corrections. The page
has no new part: it only hides the card of the rules when the repository has the file.

## After the second review

The review found 5 more points, and all are corrected. 4 of them have new or changed tests, and these tests failed before
the correction. The fifth removed code without an effect. One older test expected one of the errors, so its data changed.
The migration `20261229110000` lets two changes of the same field stay out.

A look in headless Chromium with invented data and the false GitHub: "Take back" on an earlier run, with a newer preview
open. The page showed "Take back: running" and the Stop button. After "Stop", the button was gone and the newer preview was still open.
There was no error in the console, and `scrollWidth` was equal to `clientWidth`.
Pictures: [1280](earlier-1280.png), [375](earlier-375.png).

## After the third review

The review found 2 more points, and both are corrected. 3 new tests failed before the correction and pass after it.

- A row for the assignee that needs a missing status, such as `Stale`, does not go to "Left out" any more.
- "Show again" is off, and Koba refuses it, while Koba works on the board. No new picture: only this button turns off.

## After the fourth review

The review found 2 more points, and both are corrected. Both are about the value `false` where a file needs a text, a list,
or a time. Koba took it for "no value" in the check, and then the page or the preview had an error.

- `"schedule": false` for a board in `koba.json` is now an error that names the field. `null` still means "only by hand".
- `false` for `status.missing`, and for `labels` or `about` of a milestone, in `.koba/board.json` is now such an error too.

The tests of both files failed before the correction and pass after it.

## After the fifth review: main 0.31.0

The review found 4 points, and all are corrected. All 4 needed the newer main, so the branch now has main at `e6cde20`.

- The 8 files with a conflict have both sides.
- A board gives no "The review is ready" any more, for an empty preview, a run, or a "Take back".
- The notification of a board opens `/boards/<owner>/<name>`.
- MCP, the API, and `koba page` have the page `board`, which only reads. `tasks` names the boards in their own part.

Two more points, which no review found:

- "Remove" for a waiting job of a board ended the server of the tasks when the database did not answer. Now the job stays, and
  "Remove" gives an error.
- At 375 pixels, the page Tasks was 814 pixels wide, because the table of the boards did not scroll in its card. Now it does.

The new tests failed before the corrections and pass after them.

A look in headless Chromium at the merged code, with invented data, the false GitHub, and a new database:

| Check | Result |
|---|---|
| The schedule makes a preview | 1 notification, "8 changes wait for you" |
| A click on the notification | Opens `/boards/example/repo` with the 8 changes |
| A later empty preview | No notification of the board |
| "Change", a stop, "Do the rest", and "Take back" | All work, and the notification is done |
| `scrollWidth` and `clientWidth` of Tasks and of the board | 1280 and 1280, 375 and 375 |
| Errors in the console | None |

Pictures: [the notification](notification-1280.png), [Tasks at 375](tasks-375.png).

The full check of the merged code ran two times, and both runs were green: 1,427 tests, 0 failures. The second run has the
correction of the page Tasks. Version 0.31.1 of main did not exist yet, so it needs one more merge.

## Not tested

- **No request that writes went to the real GitHub.** It is not proven that the sign-in of Koba can change a milestone, a
  label, a status, or an assignee. If a right is missing, the first run stops and names it.
- The real model did not write a draft of the rules. The tests use a false one.
- The new tests did not run before the code was there, so I did not see them fail first.
- Light mode.
