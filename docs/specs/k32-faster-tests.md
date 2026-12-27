# K32: Run the full tests in less than half of the time

Issue: #61. Release: the next free patch version. State: built, not released.

## Goal

The complete `mise run verify` takes less than half of the time, with the same tests and the same strength.

## Measured first

The base is `6487d66`, on macOS with 10 cores. The load is the one of the last minute. Other work ran on the
computer, so these numbers show where the time goes. They are not the official times of K32-AC6.

| What | Time | Load |
|---|---|---|
| Both halves together, 742 tests, 0 failures | 554 s | 4 to 22 |
| Half 1: 387 tests | 53 s in parallel, 498 s one after the other | |
| Half 2: 355 tests | 35 s in parallel, 131 s one after the other | |

The tests of the slowest files run one after the other. In a trial with four parts, they took:
`runner_test.exs` (234 s), `watch_test.exs` (119 s), `step_session_test.exs` (55 s), and `work_test.exs` (45 s).

A second run of `runner_test.exs` alone took 239 s at a load of 8 to 10. A trace shows its programs:

| Programs in `runner_test.exs` | Number | All together | Each one |
|---|---|---|---|
| Git, started by `Koba.Command` | 782 | 96 s | 122 ms |
| The programs and sessions of a step, started by `Koba.Command` | 176 | 105 s | 598 ms |
| Git, started without `Koba.Command` | 833 | 16 s | 19 ms |

## Cause

1. **`priv/run.pl` sees the end of its program too late.** It looks only each 0.1 s. `git --version` takes
   122 ms with it (the median of 20). With a signal at the end of the program, it takes 28 ms.
2. **The two halves are not equal.** Mix gives the files to the halves by their names, not by their time. Half 1
   needs 551 s, and half 2 waits for it after 167 s.
3. **41 test files are not parallel.** The large ones use one process with a fixed name (`Koba.Work.Server`,
   `Koba.Work.Programs`, `Koba.Jido`, `Koba.Tasks.Lanes`, `Koba.Sessions.Readers`), the settings of the
   application, the variables of the computer, or a shared connection of the database.
4. **Some tests wait for a time.** `watch_test.exs` proves limits in seconds, so most of its time must stay.

A trial had only the signal of cause 1 in `priv/run.pl`, and a change of the wait in `priv/work/claude.pl`.
`runner_test.exs` then took 158 s in place of 239 s, with 27 tests and 0 failures, while two other parts ran at a
load of 9 to 16. The change in `claude.pl` was wrong: K23-AC55 failed, because a session can close its output
before it ends. So this trial does not show that such a change is safe.

## Decisions

1. **`priv/run.pl` ends as soon as its program ends.** The end of the child stops the wait. The look each 0.1 s
   stays, for a signal that comes too early. This changes the product, and it also makes Koba faster. The time
   limit, the end of all children, and the exit status stay the same.
2. **Three parts in place of two halves,** with almost the same time for each part. The pool stays 8. Three
   complete runs and Koba then use at most 3 × 3 × 8 + 10 = 82 connections, and a normal user gets 97. Four parts
   would need 106, so they are not permitted.
3. **A new test file gets a part by itself.** Nobody must add it to a list, and no file can be forgotten.
4. **`verify` and `checks:test` run the same parts.** Step 9 runs `checks:test`, and each ticket waits for it.
5. **A file becomes parallel only where this is simple.** The name of a process and the settings of the
   application stay as they are when a change needs new code in many modules of `lib`.
6. **A wait becomes shorter only when the test stays as strong.** A test that proves that nothing occurs still
   needs its time.
7. **One script runs all parts, and it always cleans up.** `scripts/test_run.pl` starts the three parts and waits for
   all of them, also when one fails. The names of the failed tests come last, because Koba keeps only the last
   6,000 characters of a check. A second process, the guard, is outside the tree of the script. It ends the
   processes of the parts and removes their databases, also when somebody stops or kills the script. A failed run
   thus takes as long as a good one, and one correction gets the failures of all parts.
8. **The times before and after have the same base.** The old and the new code run in turn, three times each, so
   that the other work on the computer changes both. If `main` moves, both are measured again, or this spec
   says what is different.

## Limits

- No test becomes weaker, and none is skipped. The number of tests is the same or higher.
- No check of `verify` becomes optional.
- PostgreSQL needs no restart, and its limit stays the same.
- The tests never use the real repository, the database `koba_dev`, port 4150, or `~/.koba`.
- `mise.toml` is a control file, and it changes for decisions 2, 4, and 7. The plan must name it. No other control
  file changes: not `.koba/`, and not `.github/`.
- #62 changes some of the same test files. The branch moves to the newest `main` before the review.

## Criteria

```gherkin
Scenario: K32-AC1 The end of a program
  Given a program that ends at once
  When Koba.Command runs it 20 times
  Then the fastest run takes less than 100 ms, the time of one look
  And the output and the exit status are the ones of the program

Scenario: K32-AC2 The other ends of a program
  Given a program with children
  When its time limit passes, or the process that started it ends
  Then the program and its children end, and a passed limit gives the status 124

Scenario: K32-AC3 The connections
  Given the number of parts in mise.toml and the size of the pool
  When three complete mise run verify and Koba run at the same time
  Then the pool has 8 connections, and all together need fewer than 97

Scenario: K32-AC4 Each test in one part
  Given all test files in test/, and one new file
  When the files get their parts
  Then each file is in exactly one part, and no part is empty
  And verify and checks:test run all parts, and a part that fails stops them with an error
  And that error comes after the end of all parts, with the failed tests in the last 6,000 characters

Scenario: K32-AC5 The same tests
  Given the names of the tests of the base
  When the names of the tests after the change are compared with them
  Then no name is missing, and the number is the same or higher
  And no test is skipped or excluded

Scenario: K32-AC6 Less than half of the time
  Given three complete mise run verify of the base and three of the change, in turn, on one computer
  And no other full test run at that time, and the load beside each time
  When the medians are compared
  Then the time after is less than half of the time before, and each run ended with status 0

Scenario: K32-AC7 Ten runs
  Given one commit with the change
  When ten complete mise run verify run one after the other, with nice and with a new seed each time
  Then each run ends with status 0, with the same number of tests and 0 failures

Scenario: K32-AC8 Nothing real
  Given each part of a test run
  When it starts
  Then its database is a new one with a name that starts with koba_test, and its port is not 4150
  And the home folder of a false agent is in the temporary folder of the run
  And a failed or stopped run leaves no process and no database
```

## Proof

The tests have the identifiers in their names. The tests of a program that ends are in
`test/koba/command_test.exs`, and the tests of the parts are in `test/koba/test_run_test.exs`. K30-AC6 stays, and it
counts the real number of parts.

A computer with other work cannot prove K32-AC5, K32-AC6, and K32-AC7 again in each run. So their complete runs occur
one time, at the end of step 7. `evidence/k32/` gets the names of the tests of the base, and one line for each complete
run: the commit, before or after, the seeds, the number of tests, the failures, the time, the load at the start and at
the end, and the status. A test reads these files and compares them as the criteria say. Later steps use this
proof while the commit has the same tests.

**A change after the ten runs.** A change of a test or of `lib` needs the ten runs again, because it can add a race, and
only many runs find a race. When a later review asks for a change only in scripts, texts, or the proof test, three
complete runs on the new code are enough. Such a change does not touch what the tests do, so three runs show that the
parts still start, end, and count the same tests. The owner made this rule in step 11.

Before each measured run, look for another full test run, and wait until it ends. Never stop a program of
another ticket. The base runs in a scratch clone without a remote.

## Plan

Each change starts with its test, and the test must fail first. Step 7 does all changes, in this order.

1. **The base.** Make a scratch clone of the base without a remote. Write the names of its tests to
   `evidence/k32/names-before.txt`: load each test file without a run, and read `__ex_unit__().tests` of each module.
   The base has 83 files and 742 tests, and none is skipped. *Test:* the number is 742.
2. **`priv/run.pl`** (K32-AC1, K32-AC2). An empty `$SIG{CHLD}` before the `fork` ends the wait. `stop` sets it
   back to `DEFAULT`, so that the 2 seconds for a slow end stay. `priv/work/claude.pl` does not change. *Tests in
   `command_test.exs`:* 20 short programs, with the output and the status; a long output directly before the end,
   which must be complete; a passed limit and an ended caller, each with a child that must end. Then run
   `command_test`, `runner_test`, `step_session_test`, `watch_test`, `gate_test`, and `action_test`.
3. **The list of the parts** (K32-AC4). `scripts/test_parts.exs PART PARTS` prints the files of one part. It reads
   `scripts/test_times.txt`, with the seconds of the slow files, and takes the longest file first for the part
   with the least time. A file that is not in the list counts as 3 seconds. A name of a file that is gone changes
   nothing. *Tests in `test_run_test.exs`:* all files and one new file, each one time, and no empty part.
4. **The three parts** (K32-AC3, K32-AC4, K32-AC8). `scripts/test_part.sh PART PARTS` replaces
   `scripts/test_half.sh`. It stops when the list is empty or has an error. In `mise.toml`, `verify:test:1` to
   `verify:test:3` run it, the new task `verify:test` needs all three, `verify` needs `verify:test`, and
   `checks:test` runs `mise run verify:test`. *Tests:* the script with a false `mix` gives its database, its files,
   and the status of a failure, and it removes the database. A copy of `mise.toml` with a false script and a false
   `docker` runs `checks:test`: three parts, and an error when one fails. The test of K30-AC6 keeps its name
   and counts the parts in `mise.toml`. A new `agent_fixture_test.exs` looks at the home folder of a false agent.
5. **A trial.** Measure the time of each file with `--slowest-modules`, and write the list of change 3 again. Then
   run one complete `verify` of the base and one of the change. When the change takes less than 45 % of the time,
   omit change 6.
6. **Only when the trial is too slow,** one at a time, with a new trial after each one:
   - The false programs of `agent_fixture.ex` become links to one file for each run, because the first start of each
     new file takes about 129 ms. The programs then find their folder from their own path.
   - The small files that have no fixed process, setting, or shared connection become parallel.
   - The waits of `look_for` become shorter, but they stay as long in total.
7. **The proof** (K32-AC5, K32-AC6, K32-AC7). First run `mix precommit`. Then copy the change to a scratch clone,
   and do not change the code after that. Run base and change in turn, three times each, and then the ten runs with
   `nice`. A script writes one line to `evidence/k32/runs.csv` after each run, so a stop loses only one run. Write
   `names-after.txt`.
   Last, add `test/koba/test_proof_test.exs`, which reads these files. It cannot be in the measured runs, because
   its files do not exist before them. One more complete `verify` runs with it.
8. **The texts.** `evidence/k32/NOTES.md`, the times in this spec, `CHANGELOG.md`, and the comment in
   `config/test.exs`. No page changes, so no look in a browser is necessary.

Step 11 replaced a part of change 4: `scripts/test_run.pl` now starts the parts, and `verify:test` runs it. The tasks
`verify:test:1` to `verify:test:3` are gone, and `checks:test` only needs `verify:test`.

Koba commits after step 7, so the commit of the measured code does not exist in the branch at that time.
`runs.csv` therefore has the base commit and a digest of the measured files. `NOTES.md` has the command for this digest,
which omits `test_proof_test.exs`. A later step runs the command, and the same digest means the same code and
the same tests.

After the rebase of step 10, `scripts/test_times.txt` also gets the slow files of #62. When `main` moved, measure base
and change again for K32-AC6, or write here what is different.

**Risks.** A child in the background that writes after the end of its parent had up to 0.1 s for this. Now it has
almost no time. The tests of change 2 show if a program of Koba needs it. The slowest file sets the lowest time of a
part: `runner_test.exs` took 158 s in the trial, and half of the base is 277 s.

## Times

| Run | Before | Load | After | Load |
|---|---|---|---|---|
| 1 | 572 s | 5.4 to 10.9 | 253 s | 8.6 to 23.8 |
| 2 | 555 s | 7.3 to 5.1 | 214 s | 5.5 to 9.0 |
| 3 | 557 s | 8.1 to 4.3 | 211 s | 3.8 to 7.9 |
| Median | **557 s** | | **214 s** | |

The time after is 38 % of the time before. The ten runs with `nice` took 212 to 229 s, each with 752 tests and 0
failures. The base has 742 tests. All runs, also the ones that do not count, are in
[evidence/k32](../../evidence/k32/NOTES.md).

The trial of change 5 took 214 s, so change 6 was not necessary. The first series of ten had one failure, from a race
in a test of `watch_test.exs` that the base also has. The test now waits for the end of a look, and the ten runs started
again.

**`main` moved during these runs,** from `6487d66` to `916547e` (0.24.0, #62). Base and change were both measured on
`6487d66`. #62 adds tests to `runner_test.exs`, `work_test.exs`, `api_command_test.exs`, and other files, and it adds
`permission_test.exs`, `api_act_test.exs`, and `once_test.exs`. It changes no file that the measured code of
this ticket changes in `mise.toml`, `scripts/`, `config/`, `priv/`, or `test/`. The correction after the rebase changes
two test files of #62: `api_act_test.exs` and `api_command_test.exs`. The times here do not include the tests of #62.

After the rebase on `916547e`, one `verify` had 1 failure and took 226 s at a load of 6 to 9. The failure came from a race
in a test of K31-AC1, which the test of #62 had. Two tests of K31-AC1 now wait for the session of step 2, and
`scripts/test_times.txt` has the slow files of #62. After that, one complete `verify` took 248 s, at a load of 8.0 to 9.5.
Ten more with `nice` took 244 to 261 s. Each one had 826 tests and 0 failures. `main` has 813 tests, and none is missing.

The old code was not measured on `916547e`, so the 38 % is only for `6487d66`. The time is longer than 214 s, because
#62 added 71 tests, and most of its slow ones run one after the other.

After that, one `verify` in step 9 failed in part 3. Four tests did not wait for the last write of Koba. They now wait, with
the same assertions. [NOTES.md](../../evidence/k32/NOTES.md) has the trial
that found these tests, and its limits.

Step 11 then added `scripts/test_run.pl` and four tests. Ten complete runs with `nice` on that code took 261 to 304 s, each
with 830 tests and 0 failures. The next review found that the script could hide a database that stays. The correction
added one test, so ten new runs were necessary. They took 266 to 316 s, at a load of 4 to 26. Each one had 831 tests
and 0 failures. Another full test run worked during a part of 4 of them.

**`main` moved again,** to `e917101` (#63), which adds 23 tests. The branch now has 854 tests, and `main` has 836. The two
tickets had corrected the same race, so the branch keeps only `settled` of #63. `scripts/test_times.txt` has the times of all
slow files again. `lib` and tests changed, so ten new runs were necessary. They took 246 to 309 s, at a load of 6 to 14.
Each one had 854 tests and 0 failures. No other full test run was seen at the same time. These are the runs that the proof test reads. The old
code was not measured on `e917101`, so the 38 % stays only for `6487d66`.
During the runs, `main` moved to `7283c73`, which changes only the number of the version and `CHANGELOG.md`.
