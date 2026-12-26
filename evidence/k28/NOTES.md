# Evidence for K28: ask at once when only the owner can permit a change

Date: 2026-12-26. The code of this change, before its commit, on macOS.

## Before the change

A copy had the old code of `lib/` and `priv/work/`, and the new tests. In seven test files, 24 tests failed there:
11 in `gate_test`, 2 in `next_test`, 2 in `handoff_test`, 1 in `program_git_test`, 1 in `program_test`, 6 in
`evidence_test`, and 1 in `questions_live_test`. Three of them are older tests that now have another expected
result. The tests in `runner_test` and `step_session_test` did not run on the old code.

The new test for K28-AC18 in `gate_test` also passed on the old code: the old check already accepted a commit
that names only its own ticket. Only the texts for the agent are new there.

## The page

The server had its own port, its own database, `KOBA_SESSION_PREFIX=test-`, and synthetic data. It read no
repository of the owner and no tracker, and started no agent. The program of Koba made the two questions
from two synthetic refusals. Nobody pressed an answer.

Chromium opened both questions at 375 and at 1280 pixels, in light and in dark mode: 8 looks. Each time:

- The difference and the reason were visible without a click.
- "Take it out" was the recommended answer, and it was the first one.
- The page was not wider than the screen. The difference had its own box, and the keyboard could scroll it.
- The console had no error, and no page loaded anything from another server.

| Picture | What it shows |
|---|---|
| [control-1280-light](control-1280-light.png), [control-1280-dark](control-1280-dark.png) | A change of `mise.toml`, with the reason of the agent |
| [control-375-light](control-375-light.png), [control-375-dark](control-375-dark.png) | The same on a small screen |
| [cut-1280-light](cut-1280-light.png), [cut-375-light](cut-375-light.png) | A long difference without a reason. The page says that a part is missing. Taken before the correction below: the note now also names the files |
| [hidden-1280-light](hidden-1280-light.png), [hidden-375-light](hidden-375-light.png) | A difference with a removed key. The page says that a part is not shown |

## The tests

`mix precommit --partitions 3`, with its three parts at the same time and a new database for each part: 680
tests, 0 failures (257, 177, and 246). This was before the correction below.

## The correction after the review

Koba removed text that looks like a key from the whole difference at once. After an empty `token=`, it also
removed the next line, and the page did not say so. The new tests failed on the old code: 2 in `program_test`,
1 in `questions_live_test`, and 1 in `runner_test`. Koba now cleans each line alone, and the question says when
a part is not shown.

Chromium opened a synthetic question with a removed key at 375 and at 1280 pixels, in light and in dark mode.
A test server with its own port and its own database gave the page. Each time the note named the files and the
commit, each line had its sign, the page was not wider than the screen, and the console had no error.

When a key has its name on one line and its value on the next line, the value stays visible, if the value itself
does not look like a key. The difference is only in the local database and on the page.

## Not tested

- A real run with a real tracker, a real push, and a real session of Claude. The tests use a local server of
  Git and a false `claude`.
- A step on another computer through Rex.

## Found, and not changed

`priv/work/program.pl` calls `tell(...)` for the lines "Koba runs ...". Perl takes its own `tell` there, and not the
function of this file, so Koba does not get these lines. `perl -c` shows the warning also for the old code.
