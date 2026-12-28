# Evidence for K32: run the full tests in less than half of the time

Date: 2026-12-27. The base is `6487d66`, and `origin/main` was the same commit at that time. macOS with 10 cores. Base
and change ran in two scratch clones without a remote. Other work ran on the computer, so each line has its load.

## The files

- `names-before.txt` and `names-after.txt`: the names of all tests, read from `__ex_unit__().tests` of each module
  without a run. The base has 742 tests, the change has 752, and no name is missing. No test is skipped.
- `runs.csv`: the complete runs that count. `code` is `before` or `after`, `priority` is `plain` or `nice`, and
  `other_run` says if another full test run worked at the same time.
- `not-counted.csv`: all other runs, each with its reason. It also has the 31 older runs on `916547e`.
- `runs-new-base.csv`: the ten complete runs on `e917101` with the final code. See the last section.
- `test/koba/test_proof_test.exs` reads the two files with names, `runs.csv`, and `runs-new-base.csv`. It compares them
  with K32-AC5, K32-AC6, and K32-AC7. It does not read `not-counted.csv`.

`digest` is the digest of the measured files. This command gives it in a checkout:

```sh
git ls-files -co --exclude-standard -- assets config lib priv scripts test mise.toml mix.lock | sort -u |
  grep -v '^test/koba/test_proof_test.exs$' |
  while read -r f; do [ ! -e "$f" ] || shasum -a 256 "$f"; done | shasum -a 256
```

`test_proof_test.exs` is not a part of it, because it needs the result of the runs. Its 3 tests are not in the 752.

## The time

| Run | Before | Load | After | Load |
|---|---|---|---|---|
| 1 | 572 s | 5.4 to 10.9 | 253 s | 8.6 to 23.8 |
| 2 | 555 s | 7.3 to 5.1 | 214 s | 5.5 to 9.0 |
| 3 | 557 s | 8.1 to 4.3 | 211 s | 3.8 to 7.9 |
| Median | **557 s** | | **214 s** | |

The time after is 38 % of the time before. Each run had status 0 and 0 failures. They ran in this order:
before, after, before, after, before, after.

## Ten runs

Each run used `nice` and new seeds. Each one had 752 tests, 0 failures, and status 0.

| Run | Time | Load |
|---|---|---|
| 1 | 212 s | 8.0 to 10.3 |
| 2 | 223 s | 10.0 to 7.8 |
| 3 | 213 s | 7.0 to 7.9 |
| 4 | 213 s | 6.6 to 7.6 |
| 5 | 218 s | 6.6 to 13.3 |
| 6 | 214 s | 11.3 to 8.6 |
| 7 | 224 s | 6.9 to 14.1 |
| 8 | 228 s | 12.3 to 14.4 |
| 9 | 229 s | 11.3 to 12.5 |
| 10 | 214 s | 10.9 to 6.7 |

The session of the agent stopped during the tenth run, at 07:37 local time, and this ended the run. That run has no result and
no line. The tenth line is a new run, about two minutes later, with the same digest.

## The runs that do not count

- **Another full test run at the same time.** #62 ran its own checks. A timed run at that time is not in the medians.
- **A wrong `PATH`, three runs.** One start of the measuring script loaded the profile of the login shell. Then
  `~/.local/bin` came before the shims of mise. 19 tests of the base and 4 of the change failed with "Not logged in". One
  of these runs also had another full test run beside it. **This is an old defect of the tests, and it is not
  corrected here:** `Koba.Command` looks for `claude` in the `PATH` of Koba, and not in the one that the test gives.
  With this order, the tests start the real `claude`, with a false home folder and without a sign-in. The base has the
  same failures, so `mise run verify` depends on the order in `PATH`.
- **The first series of ten, with one failure.** Nine runs passed. In the eighth, `K23-AC46 a missing handoff waits
  until Rex is back` failed. The false Rex came back in the middle of a look: it refused the text, and then it answered
  the next question. Koba correctly makes an error of this. The base has the same test and the same code. With a refusal
  of 1 second and a look at the end, the old test failed 6 of 8 times, and the corrected one 0 of 25 times. The test
  now waits for the end of the look before Rex comes back. It proves the same as before. Then all ten runs started
  again.

The six timed runs are older than this correction, so `after` has another digest there. The difference is only
this wait in `watch_test.exs`. The ten runs with the final code took the same time.

## The tests failed first

- K32-AC1: on the old `priv/run.pl`, the fastest of 20 runs took 120 ms. The limit was 100 ms then. Since 2026-12-28 (#58),
  one look takes 5 seconds in this test, and the limit is 5 seconds. So a busy computer does not fail it. The reason is in
  [the notes of K37](../k37/NOTES.md), "The tests".
- K30-AC6, and two tests of K32-AC4: they found no part in the old `mise.toml`.
- The tests of K32-AC2 and K32-AC8 passed also before the change. They protect what must stay.

`runner_test`, `step_session_test`, `watch_test`, `gate_test`, and `action_test` passed after the change of `run.pl`:
133 tests, 0 failures. These tests show no program of Koba that needed the 0.1 s after its end.

## The last checks, with the proof test

`test_proof_test.exs` failed with the first series of ten, and it passes with the final one. Then these ran at the same
time, at a load of 5 to 19:

- One complete `mise run verify`: status 0, 755 tests, 0 failures, 243 s.
- `mix precommit` in three parts, each with the files of `scripts/test_parts.exs` and its own database: status 0 three
  times, 755 tests, 0 failures. In one row, before the last correction, it needed 503 s with 752 tests and 0 failures.

No page changed, so there is no look in a browser.

## After the rebase on `916547e` (step 11)

`main` moved to `916547e` (0.24.0, #62). It has 813 tests and the branch has 826, and no name is missing. The names
come from `__ex_unit__().tests`, as before. One name of `6487d66` is not on `main`: #62 changed
`K29-AC2 the domain has only four actions that read`, and this ticket did not. The 13 new tests are the 10 of this ticket and the 3 of
`test_proof_test.exs`, which these runs include.

**A race in two tests of #62.** Step 10 had one failure in `K31-AC1 the button and the API start the same run`:
`[{1, "program"}, {2, "claude"}]` against `[{1, "program"}]`. The test stopped its wait at the first tab, but the
program of step 1 ends, and then step 2 starts. `K31-AC1 koba start starts the same run as the button` had the same
wait. Both now wait until the last attempt is a session of Claude in its tab. Each assertion stays.

- With 1.5 s before each step of the second run, for this trial only, the old form of the first test failed with the
  same text. The old form of the second one passed, but its wait had the same defect. Both new forms passed.
- 36 runs of both tests, six at the same time, at a load of 20 to 68: 0 failures.

`scripts/test_times.txt` got the slow files of #62. The estimate of the parts is 258, 258, and 257 s.

One complete `mise run verify`, and then ten with `nice`, all with the same digest. Each one had 826 tests, 0 failures,
none skipped, and status 0:

| Run | Time | Load | Other full run seen |
|---|---|---|---|
| One without `nice` | 248 s | 9.5 to 8.0 | no |
| 1 | 254 s | 7.7 to 5.3 | no |
| 2 | 247 s | 4.8 to 13.0 | no |
| 3 | 249 s | 10.8 to 14.0 | no |
| 4 | 253 s | 12.4 to 11.7 | no |
| 5 | 245 s | 9.4 to 6.8 | yes |
| 6 | 249 s | 7.6 to 6.5 | yes |
| 7 | 244 s | 4.8 to 6.9 | no |
| 8 | 251 s | 5.2 to 7.7 | no |
| 9 | 261 s | 5.8 to 10.7 | no |
| 10 | 247 s | 10.0 to 6.0 | no |

"yes" means that the script saw more than three `test_part.sh` at one look. The tests of the parts and each `$(...)`
of the script also start one for a short time, so it can be wrong.

**Not measured:** the time of the old code on `916547e`. K32-AC6 has its proof only on `6487d66`.

The logs have lines with `erl_child_setup: failed with error 32`. They are not new: one run of part 2 with the old
`priv/run.pl` has 4 of them, and part 2 of the eleven runs has 1 to 6.

## Races in four tests, after step 9 failed once

One `mise run verify` of `42abf36` ended after 201 s, because part 3 failed. Its code had passed the eleven runs above.
**The name of the failed test is not known.** When a part fails, mise stops the other two. Their errors came last, and
Koba keeps only the last 6,000 characters.

Nine more runs of part 3, with three at the same time at a load of 7 to 29, had 0 failures. So a trial in a scratch copy
put a pause of 0.1 s after each message `:work_changed` of Koba. Each test then sees the state between two writes. A
first trial had a pause of 0.3 s only before the cost of a headless agent. The trials had all test files with a false
agent. Four tests failed because they went on too early:

| Test | Part | It did not wait for |
|---|---|---|
| `K17-AC4 a stopped agent continues` | 3 | the cost of the first turn, which a stop then loses |
| `K21-AC10 a headless program that ends before it reads the answer` | 3 | the question, which Koba opens again after the state `failed` |
| `K17-AC2 K17-AC8 an agent on a Rex server` | 3 | the end of the program that opened the session |
| `K31-AC2 K31-AC10 a second start gives the active run, and a stop ends it` | 2 | the session of step 2 |

Each one now waits for this. No assertion is gone, and `lib` did not change. With the pause, all these files pass. Without
it, the three changed files passed two times each, at a load of 12 to 28. The failure of step 9 was probably one of
the three in part 3, but this is not proved.

The digest is now `8f65cf7c09993c2ee57d00d72408de1d24323ef8e54aefd0ba264aebf8e356e7`. The names and the number of the
tests are the same as in the eleven runs above, and only the waits in these three files are different. The ten runs did not
run again at that time. The next section has the new ones.

## A failed or stopped run, and ten runs on that code

Step 10 found that a failed `checks:test` left processes and databases, and that its error could hide the name of the
failed test. `scripts/test_run.pl` now runs the parts. Four tests in `test_run_test.exs` are new, so there are 830 tests.
No name is gone. These trials used the real tests and the real PostgreSQL:

| Trial of `mise run checks:test` | Databases gone after | Processes left |
|---|---|---|
| Koba closes the input of `priv/run.pl` after about 45 s | 2 s | 0 |
| `TERM` to the script | 2 s | 0 |
| `KILL` to the script | 3 s | 0 |

A fourth trial had one false test that fails. All parts ran to their end, the status was 2, and the last 900 characters had
the names of both failed tests. The second one was the test of the stylesheet, because that clone had no built assets.

Then ten complete `mise run verify` ran with `nice`, all with the digest
`3c08940aae2021523f459689e664d9e9e015ebc8169ba3aacd8ee66d9956e284`. Each one had 830 tests, 0 failures, none skipped, and
status 0:

| Run | Time | Load | Other full run seen |
|---|---|---|---|
| 1 | 262 s | 5.2 to 6.8 | no |
| 2 | 283 s | 6.9 to 16.2 | no |
| 3 | 283 s | 16.2 to 21.2 | no |
| 4 | 304 s | 20.0 to 15.9 | no |
| 5 | 267 s | 16.6 to 9.4 | no |
| 6 | 261 s | 9.4 to 10.2 | no |
| 7 | 272 s | 10.3 to 12.2 | yes |
| 8 | 267 s | 5.2 to 16.2 | no |
| 9 | 267 s | 15.8 to 7.2 | no |
| 10 | 261 s | 7.2 to 9.7 | no |

#63 ran its own full checks during run 7. The script then waited for their end before run 8. Only the proof test and texts
changed after these runs. The times are not a new measurement for K32-AC6.

**Limits.** The script first wrote 0 tests in each line, because it did not remove the color codes. The numbers of the tests come
from the saved logs of the same runs. A stopped run can leave its folder `koba-test-*` in the temporary folder. Three databases
of the old scripts stay in PostgreSQL: `koba_test_verify_2_36337`, `koba_test_verify_1_80318`, and
`koba_test_verify_2_80317`. Their owner is not known, so nobody removed them here.

## A database that stays, and ten runs on `916547e`

The review found that `scripts/test_run.pl` removed all databases in one call of `psql`. That call gives only the status
of its last command, so a database that stayed could be hidden. Each database now has its own call. The script tries
again only the ones that stay, and it names only these. One test is new, so there are 831 tests. It failed on the old
script, with status 0 in place of 1.

A trial with the real PostgreSQL had three databases, and one of them refused its removal. The old script gave status 0
and no message. The new one gave status 1 and the name of that database only. The trial removed its databases.

A test changed, so ten complete `mise run verify` with `nice` were necessary again. All have the digest
`7c03d7c26e5ad7422099c9daa6e68236b902810d1cf936eec7c1375ee65be589`. Each one had 831 tests, 0
failures, none skipped, and status 0:

| Run | Time | Load | Other full run seen |
|---|---|---|---|
| 1 | 283 s | 20.0 to 14.2 | yes |
| 2 | 270 s | 4.1 to 12.2 | no |
| 3 | 276 s | 11.9 to 16.1 | no |
| 4 | 294 s | 11.2 to 15.3 | yes |
| 5 | 266 s | 4.5 to 10.8 | no |
| 6 | 292 s | 8.0 to 17.9 | yes |
| 7 | 272 s | 7.6 to 25.5 | yes |
| 8 | 316 s | 12.4 to 11.8 | no |
| 9 | 270 s | 11.3 to 16.6 | no |
| 10 | 268 s | 14.7 to 11.9 | no |

These ten lines, and the ten runs of the section before, are now in `not-counted.csv`, because `main` moved again.

- **An interruption.** The session of the agent ended after run 6, and its script stopped between two runs. Runs 7 to 10
  came later, with the same digest. No run was stopped, and none is omitted.
- **Other runs.** Another full test run worked during a part of runs 1, 4, 6, and 7. The script of runs 1 to 6 could
  miss such a run. It wrote "no" for run 6, but #63 started its checks at 12:42 local time, during this run, so the line now
  has "yes". The start times of the checks of #63 show no other overlap in runs 1 to 6. The script of runs 7 to 10 looks at
  the folder of each run.

Only the proof test and texts changed after these runs. The times are not a new measurement for K32-AC6.

## After the rebase on `e917101`, and ten runs on the final code

`main` moved to `e917101` (K33, #63). It has 836 tests and the branch has 854, and no name of `main` is
missing. Two names of `6487d66` are not on `main`: #62 changed `K29-AC2 the domain has only four actions that read`, and
#63 changed `K29-AC15 a read asks nothing from GitHub, Linear, or Git`. The 18 new tests are the 15 of this ticket and the 3 of `test_proof_test.exs`. The conflicts were in
`CHANGELOG.md`, `README.md`, `docs/specs/README.md`, and `api_command_test.exs`. The branch keeps both sides of the texts.

**One helper for one wait.** #63 corrected the race of K31-AC1 too, with `settled` in `test/support/api_fixture.ex`. It
waits for the same state as `wait_for_session` of this ticket, and `mcp_test.exs` and `tools_test.exs` also use it. So
`wait_for_session` is gone, and `api_act_test.exs`, `api_command_test.exs`, and `agent_fixture.ex` are the ones of `main`.
No assertion changed.

**The parts.** One run of the three parts with `--slowest-modules 100` measured all files: 854 tests, 0 failures, at a load of 5
to 9. `scripts/test_times.txt` now has these times, also the ones of the new files. The estimate of the parts is 272, 271,
and 271 s.

Then ten complete `mise run verify` ran one after the other with `nice`, all with the digest
`5d91397d4f95c46b52e2d52cf317c0e8b75726635c4d554cb09fae92421fb822`. Each one had 854 tests, 0
failures, none skipped, and status 0:

| Run | Time | Load | Other full run seen |
|---|---|---|---|
| 1 | 309 s | 10.8 to 13.0 | no |
| 2 | 251 s | 12.4 to 11.8 | no |
| 3 | 251 s | 11.0 to 14.2 | no |
| 4 | 252 s | 13.8 to 9.8 | no |
| 5 | 251 s | 9.4 to 9.3 | no |
| 6 | 251 s | 8.7 to 6.6 | no |
| 7 | 251 s | 7.3 to 9.3 | no |
| 8 | 246 s | 8.8 to 6.5 | no |
| 9 | 251 s | 6.0 to 10.2 | no |
| 10 | 262 s | 9.9 to 7.3 | no |

No other full test run was seen at the same time. These ten lines are in `runs-new-base.csv`. The script again
wrote 0 tests in each line because of the color codes, so the numbers of the tests come from the saved logs of these runs. Only
the proof test and texts changed after these runs. The times are not a new measurement for K32-AC6, and
the old code was not measured on `e917101`.

During these runs, `main` moved to `7283c73` (0.25.0). It changes only `mix.exs`, with the number of the version, and
`CHANGELOG.md`. The branch is on this commit now, and its digest is the same as in the ten runs.

## Acceptance of 0.25.1 on the real system (step 19)

2026-12-27, 15:18 to 15:24 local time. The tag `v0.25.1`, `origin/main`, and the worktree were all on `7e84570`. The release is
public and is the latest one. The digest is the same as in the ten runs on `e917101`.

**The end of a program.** `git --version` ran 20 times with each `priv/run.pl`, with an open and quiet input, as Koba gives it.
The load was about 6:

| `priv/run.pl` | Fastest | Median |
|---|---|---|
| The checkout of the running server, 0.24.0 | 115 ms | 121 ms |
| The release 0.25.1 | 25 ms | 26 ms |

The output and the status were the same each time. With a limit of 1 s, a program with a child gave the status 124, and no
child was left. A first measurement read from `/dev/zero`, so the script never waited. It does not count.

**One complete `mise run verify`,** without `nice`: status 0, 248 s, 854 tests, 0 failures, at a load of 5.4 to 10.2. No other
full test run was seen. The most connections in all databases were 38, with the 10 of the running Koba. The script looked about
each 3 s, so it can miss a short maximum. The list of the databases was the same before and after.

**A stop.** `TERM` went to `scripts/test_run.pl` after 15 s, when its three databases existed. It ended after 2 s with the
status 143. No test process of the worktree and no new database was left.

**The real Koba** on port 4150 had the same process before and after.

**Not accepted: the running server.** It started at 10:15 from the checkout at `916547e`, and it still reports 0.24.0. So it
does not use the faster `priv/run.pl` yet. This step only reads, so it did not update that checkout or start the server again. The
time of the old tests was not measured again: 248 s is not a new proof for K32-AC6.

**Later on the same day.** The Koba on port 4150 started again with 0.25.1, so it uses the faster `priv/run.pl`.
