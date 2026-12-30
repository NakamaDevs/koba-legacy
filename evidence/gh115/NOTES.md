# #115: a durable step that is lost, or only slow

Date: 2026-12-30. Issue: [#115](https://github.com/NakamaDevs/koba/issues/115).

## The answer

Both occur, and they are two different states.

| | State A: the step is lost | State B: the step is slow |
|---|---|---|
| `held` | has the reason | empty |
| `queued_at` | has a time | empty |
| Attempt of the step | none | one, open |
| Cause | A request for a look came while the process of the run still ended its turn | The program of the step gave no sign in the limit of the test |
| In a real Koba | The slow look starts the step, at most 15 seconds later | No defect |
| In a test | The step never starts, because the server of a test has no tick | The test fails at its limit |

## State A: a test gives it each time, and the code is corrected

A step that cannot start gets `held` and `queued_at`, and its process then ends its turn. When the queue opens, it asks
`Koba.Work.Server` for a look. The look found the run, but the server ignored each run whose process still lived. No
second look came from this request.

`@tick` is 3 seconds and a look at the places is in each fifth tick, so a real Koba starts the step at most
15 seconds later. A test starts the server with `tick: nil`, so the step stayed in the queue to the limit of the test.

The test `#115 a step that can leave the queue starts, also when its process still ends its turn` in
`test/koba/flow/queue_engine_test.exs` gives this state without a high load. It stops the process of the run, opens the
queue, waits for the end of the look, and lets the process go on.

| Code | Result |
|---|---|
| Before the correction | 1 run, 1 failure after 62.5 s: the run stays with `held: "paused"`, `turn: 1`, `wakes: 1`, and no attempt for step 6 |
| After the correction | The file passes: 4 tests, 0 failures in 52.7 s |

A first look without the stop of the process gave the same state in 2 of 2 runs: after `Queue.start/0` and a quiet
server, the run kept `held: "paused"`. A second `Server.places/0` then started the step.

The correction: the server remembers a run that had a place while its process lived. When this process ends, the server
looks again. No limit of time changed.

## State B: the state in the issue

The table in the issue has `held` empty and `queued_at` empty. `insert/7` in `lib/koba/work/runner.ex` empties these two
fields only in the transaction that adds the attempt of the step. So that run had its attempt, and the step was not
lost. The message "Step 6 waits for ..." was old, because the code of that time did not change it. The code of now
writes "Step 6 starts" in the same transaction.

The comments of the issue give the cause of the slow program: all test runs shared one PostgreSQL, it refused 165
connections in 40 minutes, and one durable turn waited 23 seconds for a connection. `v0.31.1` gave the tests their own
server.

## What these notes do not prove

- The two failures of the issue were not reproduced. The report of each test did not show the attempts, so state B for
  them comes from the fields of the run and from the code, not from a second run.
- The test file did not run 20 times at a high load. It ran one time after the correction, while another complete test
  run used the computer.
- State A needs a request that comes during the end of a turn. These notes do not say how often it caused a red check.
- A run of one test file by hand uses the default test database. A second run of a durable test at the same time
  empties its tables. One run here failed for this reason, with a run that was gone. Its result was discarded. The
  results above are from a database of its own, with `KOBA_TEST_DATABASE`.
