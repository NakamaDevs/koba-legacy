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

## Correction of the push

In step 12, the `pre-push` hook stopped the push: 2 of 1,054 tests failed, both in `tasks_live_test.exs`. The same
2 tests failed again on their own, at a load of 120 to 210: `no matching message after 100ms`. They wait for a
process of `lib/koba/tasks/`, which this ticket did not change. `test/test_helper.exs` now gives `assert_receive`
5 seconds. After this, the file passed 9 of 9 times at a load of 120 to 210. No test and no check was removed.

The next `mise run verify` had 1 failure of 1,054 tests, at a load of about 350: "K31-AC1 koba start starts the same run
as the button". It started two runs together in one clone. Then `git worktree add` can fail with
`failed to read .git/worktrees/.../commondir`: 3 of 965 tries in a loop without Koba. With this error forced in one run,
the test failed in the same way. This test and the same tests in `api_act_test.exs` and `tools_test.exs` now wait for the
first run before they start the second one. Koba itself can still get this error when two tickets of one repository start
at the same moment. Then step 1 fails, and Claude corrects it. This was so before this ticket, and it needs its own ticket.

## Correction of the local checks

In step 9, `mise run verify` had 1 failure: "a Git that hangs has a limit, and the other clones are complete" in
`test/koba/connector/state_test.exs`. This ticket did not change the code that it tests. The test gave all commands of
Git for the good clone 3 seconds, and the average load of the computer was about 109 in those 15 minutes. With a false `git` that waits 0.5 seconds
before each command, the test failed in the same way. The limit in the test is now 20 seconds, and it passes with the
same slow `git`. The test of the named pipe had a limit of 1 second for Git, and it now has 10 seconds. The limits of
Koba itself and the assertions did not change.

The next `mise run verify` had 11 failures of 1,054 tests in four files, all with `The run stays` at step 1. This step
runs many commands of Git and changes nothing in the database in this time. `wait_for` in
`test/support/agent_fixture.ex` stopped after 5 seconds without a change. With a false `git` that waits 0.6 seconds
before each command, two of these tests failed with the same error. The limit of the three wait functions in this file
is now 30 seconds, and the two tests pass with the same slow `git`. The assertions and the limits of Koba did not change.

## Acceptance of the release (step 19)

2026-12-28, 11:46 to 11:57 local time. The tag `v0.27.1`, `origin/main`, and the worktree were all on `18fd8be`. The
release is public and is the latest one.

**The Koba of the owner on port 4150 does not have this version yet.** `koba status` says 0.26.1, and its checkout is at
`3c0d6b7`, 15 commits behind `main`. This step only read there: `koba status`, `koba show`, and one page. So this step did not see
the new buttons with real runs yet.

So a new clone of the tag, from GitHub, ran in the test environment with a real server and with invented data. It had an
own database, port, and home folder, and the false `rex` and `open` of the tests. Chromium pressed the buttons with Tab
and Enter. The results at 1280 and 375 pixels were the same.

| Check | Seen |
|---|---|
| K38-AC1, AC2, AC9 | The main button, "works now", and the button of step 16 all focused the pane of "16 Release (2)". Step 13 showed "13 On main". After a correction, the main button showed "17 Deploy, fix 1" |
| K38-AC3 | The main button was there between two steps, with an open try without a tab, and after the end of the run. It showed the newest saved tab |
| K38-AC4 | One state was a button. Between two steps and after the end, none was |
| K38-AC5 | Steps 12, 13, 14, and 16 had a button. Step 15, with a closed tab, had none |
| K38-AC6 | The order was `client ls`, `block focus`, `session.select`, `open`. Without an app, only `client ls`, and "Open the Rex app first" |
| K38-AC7 | "The tab 17 Deploy, fix 1 is closed. The Rex app shows the session of the ticket." The button went away, and the focus went to the main button |
| K38-AC8 | The error of Rex, and "The Rex session of this ticket is closed." No `session.select` and no `open` |
| K38-AC10 | A new tab and a correction, without a click, sent only `window ls`. The start of a tab by Koba itself was not part of this look |
| K38-AC11 | Each command had `-S mini`, and the page named the tab |
| K38-AC12 | With a `rex` that did not answer, the page was there after 52 and 61 ms, with the main button only. The other buttons came with the answer |
| K38-AC13 | With an unknown host name, "works now" was text, there was no button, and no program started. The live connection was refused, so the refused event is only in the tests |
| K38-AC14 | Steps 99 and `x` gave "This step has no tab in Rex." and sent nothing |
| K38-AC15 | `scrollWidth` was 1280 and 375, and the console had no error |

The first look had a mistake in its script: it gave the run the state `done`, which Koba does not have. The page then
failed. With the real state `ended`, all checks passed.

On the same clone, the five files with tests of this ticket passed: 69 tests, 0 failures.

## The first use with a real Rex

2026-12-28, 23:51 local time. The owner clicked "Open in the Rex app" on #76, after its session was closed. The page showed
`SessionNotFoundOnServerError`, and not the text of K38-AC8. **So the acceptance above was wrong: it used only a false Rex.**

Koba looked for `session target "..." not found`. The real texts are different:

| Command | Text of the real Rex |
|---|---|
| `block focus`, closed tab, open session | `Error: block target "block:..." not found` |
| `block focus`, closed session | `Error: block target "block:..." not found: session scope: session "session:..." not found` |
| `session.select`, closed session | `Error: The operation couldn’t be completed. (...SessionNotFoundOnServerError error 1.)` |

The tests now have these texts. Three of them failed on the old code, and pass now. With the corrected code and the real
Rex, the closed session of #76 gives "The Rex session of this ticket is closed.", and Koba sends nothing to the app.

## Not tested

- A click with a real Rex for an open tab, for the newest of two tries, and for a closed tab in an open session.
- A real Rex on another computer.
