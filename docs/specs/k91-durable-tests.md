# K85: Run the tests of durable steps in each complete check

Issue: [#150](https://github.com/NakamaDevs/koba/issues/150), part of [#119](https://github.com/NakamaDevs/koba/issues/119).
Target release: `v0.32.1`. State: in work.

## Goal

A green `mise run verify` also proves the runner with durable steps (`KOBA_DURABLE_STEPS=on`). Today it proves only the
runner without them, and one test failed with them before the release of `v0.32.0`.

## Measured first

The base is `6af3feb`. `KOBA_TEST_DURABLE=1 mix test test/koba/runner_test.exs` gave 47 tests and 1 failure in 289 s, in
one run. `K50-AC4 a sign-in that ended keeps the model` failed.

The defect is in the setup of the test. A stop ends the process of a run, also during a query. All processes of the
test share one sandbox connection, so this connection closes for all of them.

## Words

The **default mode** is the runner without durable steps. The **durable mode** is the runner with them.
The **runner tests** are all tests that `test/koba/runner_test.exs` has in the default mode.

## Decisions

1. **The durable mode uses committed writes,** with `Koba.StepsFixture.committed!/0`, as `engine_test.exs` does. The default
   mode keeps the sandbox. The assertions stay the same, with two exceptions. After a new start of Koba, a durable
   session still works, so it does not start again (K48-AC2). And a durable turn that waits does not look for a lost tab by
   itself: the next look of the server does it. The two tests have the exact result for each mode.
2. **All runner tests run in both modes.** A list of selected tests can miss a new test. So a new runner test gets both
   modes by itself.
3. **The three parts of [K32](k32-faster-tests.md) stay.** The durable mode runs inside them. A fourth part at the same time
   would need 106 connections, and a normal user gets 97.
4. **Each part stays one call of Mix with one database.** The durable mode is a test file for `scripts/test_parts.exs`, so the
   script divides it as each other file. The cleanup of K32-AC8 and the list of failed tests then need no change.
   The two modes go to different parts, because each one is among the slowest files.
5. **`KOBA_TEST_DURABLE=1` stays,** for a run of one file by hand.
6. **The helper `middle!` in the tests gives its run the engine of the setting.** Before, it always gave the old runner, so
   most tests with `KOBA_TEST_DURABLE=1` did not test durable steps.
7. **Committed writes use the kind of pool of the real Koba,** with the same 8 connections. The pool of the sandbox gives a
   connection to a process until this process ends. The processes of one durable turn took all 8, and then a test waited 24 s.
8. **`AGENTS.md` gets the rules for the end of work.** They apply to each ticket, not only to this one.

## Limits

- No code in `lib` changes. If a runner test finds a defect of the product in the durable mode, that defect gets its own
  ticket. `verify` stays red until its correction, so it still stops the release.
- No test is skipped, excluded, or weaker, and no failed test runs again by itself.
- Only the runner tests get the second mode. The tests of the queue do not get it here. One of them gets a wait, because the
  faster connections showed a race in it. See `evidence/k85/NOTES.md`.
- `verify` takes longer. The issue gives no limit for this. Koba stops a check after 20 minutes, so K85-AC5 uses that limit.
- The owner decided on 2026-12-29: one complete run of the change is enough for K85-AC5. The base gets no measurement, and
  other test runs on the computer do not matter. So this ticket does not say how much longer `verify` takes.
- The tests use only databases with a name that starts with `koba_test`. Committed writes empty all tables there.

## Criteria

```gherkin
Scenario: K85-AC1 The runner tests pass in both modes
  Given a new test database for each mode
  When the runner tests run in the default mode and in the durable mode
  Then both modes have the same names of tests, and no test is skipped
  And each test passes
  And the durable mode uses committed writes, and the default mode uses the sandbox

Scenario: K85-AC2 The complete check runs both modes
  Given the real task verify and the real list of its parts
  When the parts get their files
  Then the default mode and the durable mode are each in exactly one part, and these parts are different
  And a failed test in one of the two modes gives verify a status that is not 0
  And the end of the output names the failed test and its mode

Scenario: K85-AC3 The durable mode cannot disappear
  Given a copy of the test files without the durable mode
  When the test of K85-AC2 looks at the parts of verify
  Then it finds that the durable mode is missing, and it fails

Scenario: K85-AC4 The connections
  Given the real number of parts and the size of the pool
  When three complete mise run verify and Koba run at the same time
  Then verify still has three parts with 8 connections each
  And all together need fewer than 97 connections

Scenario: K85-AC5 The time
  Given the change on its branch
  When step 9 of the ticket runs one complete mise run verify
  Then it ends with status 0
  And its recorded time is less than 20 minutes

Scenario: K85-AC6 The rules for the end of work
  Given AGENTS.md
  Then it says that the failing test comes first
  And that work is done only after the complete verify is green on the exact files
  And that a setting is ready for use only when verify tests it
  And that a defect found after a ticket passed its checks gets its own ticket, and adds no work to the finished ticket
  And that a red verify still stops a release
```

## Plan

A trial in a copy of `6af3feb` had the parts 2 and 3 below. All 47 runner tests passed in the durable mode with committed
writes, in one run. It ran in three groups at the same time, and each group had its own database. This does not measure the
time of `verify`.

Each part starts with its test. Run only the named files after each part, each in a new `koba_test…` database.

1. **No run of the base.** The owner removed it on 2026-12-29. See the limits.
2. **The check of the parts** (K85-AC2, K85-AC3), in `test/koba/test_run_test.exs`.
   - One function takes a folder, asks the real `scripts/test_parts.exs` for the files of each real part, and asserts that
     `runner_test.exs` and `runner_durable_test.exs` are each in exactly one part, and not in the same one.
   - K85-AC2 calls it with the names of the real test files. This fails first, because the durable file does not exist.
   - K85-AC3 calls it without the durable file, and expects the `ExUnit.AssertionError`.
   - Another test of K85-AC2 uses a false `test_part.sh`, as the tests of K32-AC4 do. It fails one time in each mode. The
     status is not 0, and the end of the output has the name of the test with `Koba.RunnerTest` or `Koba.RunnerDurableTest`.
   - The present K30-AC6 test already checks three parts, 8 connections, and the limit. It also gets the name K85-AC4.
3. **The two modes** (K85-AC1).
   - `test/koba/runner_test.exs` gets one new test. It reads the catalog of tasks through a second connection, outside the
     sandbox. `Koba.RunnerDurableTest` must have the engine `flow` and see the row. `Koba.RunnerTest` must have `runner` and
     see no row, but with `KOBA_TEST_DURABLE=1` it is as the durable one. The test compares with the name of its module,
     so a lost mode fails.
   - A new `Koba.RunnerCase` in `test/support/runner_case.ex` replaces `use Koba.DataCase` there. For the tag `durable`, or
     with `KOBA_TEST_DURABLE=1`, its `setup` calls `Koba.StepsFixture.committed!/0` first and then turns the setting on. Else
     it calls `Koba.DataCase.setup_sandbox/1`. It keeps the imports and aliases that the tests use.
   - A new `test/koba/runner_durable_test.exs` reads the source of `runner_test.exs`. It compiles the same body as
     `Koba.RunnerDurableTest`, with `@moduletag durable: true` and `async: false`. So each new test is in both modes.
   - `Koba.StepsFixture` gets one function that turns the setting on, and gives it its earlier value at the end. Today
     `durable!/0` always sets it to `false`. `durable!/0` and `Koba.RunnerCase` use this function.
   - Run `runner_test.exs` in both modes, `flow/engine_test.exs`, `flow/queue_engine_test.exs`, and `test_run_test.exs`.
     Also run `runner_test.exs` with `KOBA_TEST_DURABLE=1`.
4. **The times.** `scripts/test_times.txt` gets `289 test/koba/runner_durable_test.exs`. The estimate of the parts is then
   515, 515, and 514 s, with the two modes in parts 1 and 2. Correct the number if the measured one is much different.
5. **The rules** (K85-AC6). A test in the new `test/koba/durable_proof_test.exs` looks for the five rules in `AGENTS.md`, and
   fails. Then `AGENTS.md` gets them. The file must stay below 12 KiB, and it has 7.6 KiB now.
6. **The time** (K85-AC5). Step 9 of the ticket runs one complete `mise run verify` of the change, and Koba records its time.
   No test reads this time. `evidence/k85/NOTES.md` says where the proof is.
7. **The end.** Add a line in `CHANGELOG.md`. Compile without warnings, format, and run the changed test files one time. The
   complete run is the one of step 9.

If a durable test fails because of the product, make its own ticket, and do not change `lib` here. If the change needs 20
minutes or more, K85-AC5 fails. Do not remove a test for it. No page changes, so there is no look in a browser.

## Proof

The tests have the identifiers in their names. `test/koba/test_run_test.exs` proves K85-AC2, K85-AC3, and K85-AC4.
The complete `mise run verify` proves K85-AC1, because it runs both modes. The hook `pre-push` runs the same task, so a
failure in one mode stops the push.

The complete run of step 9 proves K85-AC5: its status is 0, and Koba records its time. A test reads `AGENTS.md` for K85-AC6.
