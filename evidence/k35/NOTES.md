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

## Acceptance of the release

2026-12-28, with the commit `3c0d6b7` of the tag `v0.26.1`. GitHub shows this release as published, and `main` and the
tag have this commit.

The gate came from a new clone of the tag, from GitHub, in a temporary folder. The old gate is the one of `v0.26.0`. Both
ran on the real history of Koba. The action was `touch` of a temporary file, so nothing was pushed.

**The 23 real commits that changed a migration**, each one against its parent. The first commit of the repository has no
parent, so it is not in the numbers.

| Condition `data` | Commits |
|---|---|
| Asked with the old gate, passes now | 5: `create_tasks`, `create_plans`, `create_work_questions`, `create_sessions`, `create_computers` |
| Asks with both | 5: `clear_cached_reads`, `add_linear_tickets`, `read_pulls_again`, `create_task_telemetry`, `create_work_attempts` |
| Passes with both | 13 |

**The case of the issue, with all other conditions true.** The change was the real `create_computers` of #56, on the
parent of its commit. The other input was invented. The old gate gave status 3, named only `data`, and did not start the
action. The new gate gave status 0, and the action ran.

**The real `create_computers` with one invented change:**

| Change | New gate |
|---|---|
| None, or a comment with `alter table, execute` | Passes |
| `alter table`, with the option or without it | Asks |
| `drop`, `execute` with `DELETE`, `TRUNCATE`, or `UPDATE`, or `Repo.delete_all` | Asks |
| `remove` in a comment, or `drop` on the line of the option | Asks |
| `destroys: true` in the review | Asks |

`mix test test/koba/gate_test.exs` on the same commit: 34 tests, 0 failures.

**The Koba of the owner on port 4150 does not have this version yet.** Its checkout is at `a54e247`, 2 commits behind
`main`, and has the old gate. So it still asks the false question until the owner updates it. This step sent no request
to it and did not change it.

After this step, on 2026-12-28 at 09:07 UTC, the owner's Koba started again with 0.26.1, and its gate is the one of the tag.

**Not seen:** a real run of a ticket in which Koba itself starts the new gate. A test with a push to a local server was
refused by the rule that only Koba pushes, so this step did not do it. K35-AC1 has such a push in its test.
