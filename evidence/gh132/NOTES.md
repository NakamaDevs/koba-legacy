# K65. Local workflow with synthetic data

2026-12-29. Base `6a1560cd2e679670297111282e8a156e74a9400b` with local changes.
Elixir 1.19.5, OTP 28.4.1, Jido 3.0.0-beta.3 and a separate test database on PostgreSQL port 54392.
The checks used three Erlang schedulers, two dirty CPU schedulers and two dirty I/O schedulers.

- `MIX_ENV=test mix test test/koba/workflow_test.exs` first gave nine failures because the module was absent.
  Jido then refused an external database transaction around its save. The scheduler now locks only the checks.
  Jido checks the previous revision on each save.
- The extended test run gave 12 tests and zero failures, seed 290318. One test stopped a process after a check
  and before its save. A new Jido instance recovered the first batch. Another test sent two concurrent requests.
  The history had one copy of each decision.
- `MIX_ENV=test mix koba.workflow --demo --run` gave `passed` for the example. A second process ran the same
  plan. Each of `api`, `web` and `join` still had attempt 1.
- `MIX_ENV=test mix koba.workflow --history wf-077faad902199d1b8dd8337e83ce2cc31809b493e23e9baaa4d8acd00f27`
  gave three records in order. The first was the plan. The first batch had `api` and `web`. The next had `join`.
  The join used the two recorded digests.

A later run used the same test database as the CLI example. The example already had the ticket of the test fixture.
Each test now uses a unique ticket. The combined workflow, delivery and history tests gave 29 tests and zero failures.
The seed was 616698. The example remained in the test database.

## The local profile

The four new tests first failed because the profile was absent. The pilot then ran on the same base revision
with two Erlang schedulers. `MIX_ENV=test mix koba.workflow --check koba` checked four selected Git paths.
Two had tracked changes, `lib/koba/work/handoff.ex` and `lib/koba/work/server.ex`.
The format check read nine Elixir files. The criteria check read this spec and the two test files.

| Plan revision | Git attempt | Format attempt | Criteria attempt | Join attempt | Result |
| --- | --- | --- | --- | --- | --- |
| 1 | 1 | 1 | 1 | 1 | Passed |
| 2, test change | 1 | 2 | 2 | 2 | Passed |
| 3, spec change | 1 | 2 | 3 | 3 | Passed |
| 4, spec change | 1 | 2 | 4 | 4 | Passed |
| 4, same inputs | 1 | 2 | 4 | 4 | Passed |

The last run kept all four digests. Their prefixes were `b0c8703499f3`, `ad3706315e15`, `c2af2721e19a` and
`b55154199d3f`. The history has no file contents or absolute paths.

`MIX_ENV=test mix test test/koba/workflow_test.exs test/koba/workflow_local_test.exs test/koba/delivery/targets_test.exs test/koba/work_history_test.exs test/koba/delivery_test.exs`
gave 33 tests and zero failures, seed 246619.

The local profile does not run the whole repository test suite. The tests ran separately against the test database.
The workflow does not authorize an action of K23.
