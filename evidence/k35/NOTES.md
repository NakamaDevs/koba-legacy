# K35: evidence of the tests and the code

Spec: [K35](../../docs/specs/k35-new-tables-lose-no-data.md). Plan: [PLAN.md](PLAN.md). Date: 2026-12-28. All test
data is invented. No page changed, so there was no look in a browser.

## Before and after the code

`mix test test/koba/gate_test.exs`, with the 9 new tests:

| Code | Result |
|---|---|
| The old `gate.pl` | 34 tests, 3 failures: K35-AC1, K35-AC2, and K35-AC9 |
| The new `gate.pl` | 34 tests, 0 failures |

The first run of the new rule found two errors:

- The program did not know a decimal number such as `0.0`, so `create_plans` still asked. The code is correct now, and
  K35-AC2 has this form.
- One invented form of K35-AC5 was wrong. The unknown atom `:delete_all_x` does not ask with the old gate either. The
  form is not in the test any more.

## The rule, broken on purpose

Each change was in a copy outside the repository, with only the 9 tests of K35. The copy without a change passed.

| Change in the copy | Tests that failed |
|---|---|
| Each file is safe | K35-AC3, K35-AC4, K35-AC6, K35-AC7, K35-AC9 |
| Take out the option and the rest of its line | K35-AC5 |
| A string can have `#{}` | K35-AC6 |
| A string can have `\` | K35-AC7 |
| A file in the base can be safe | K35-AC7 |
| A call of a private function can have arguments | K35-AC6 |
| A call of a function that the file does not define is good | K35-AC6 |

## The migrations of Koba

The old and the new `gate.pl` ran on a change with all 20 migrations as new files, in an invented repository, with the
action `true`. The text of the condition `data` names each file that asks.

| Result | Migrations |
|---|---|
| Asked before, passes now | `create_tasks`, `create_plans`, `create_work_questions`, `create_sessions`, `create_computers` |
| Asks before and now | `clear_cached_reads`, `add_linear_tickets`, `read_pulls_again`, `create_task_telemetry`, `create_work_attempts` |
| Passes before and now | the other 10 |

## One difference from the plan

The plan has a new commit for each form in a test. The first version did this, and the file took 78 s on a busy
computer. Now all forms of one test are files of one change, because the gate looks at each file separately and names
each one that asks. The test compares these names with all forms. The file then took 54 to 60 s on the same busy
computer.

## The checks

- `mix precommit`: 956 tests, 1 failure, K2-AC5. The new worktree had no built stylesheet yet, and this task does not
  build it. With the stylesheet, this test passes. The full `mix precommit` did not run a second time.
- `mise run verify`, which builds the stylesheet first: status 0, 956 tests, 0 failures, and no secret found.
