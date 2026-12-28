# K35: plan

Spec: [K35](../../docs/specs/k35-new-tables-lose-no-data.md). The code changes only `sub data` of `priv/work/gate.pl`,
with two new helper functions next to it. All test data is invented. No page changes, so no look in a browser is
necessary.

## Before the build

Run `mise run checks:setup`, because the worktree has no dependencies. Do not start a server, and do not use the
database `koba_dev`. The tests of the gate need no server.

## The changes, in order

### 1. The tests

All tests are in `test/koba/gate_test.exs`, in a new `describe`, after K23-AC19. Each name has its identifier.

- A helper gives the text of a migration from its body and its private functions. A second helper commits the files,
  puts them in `planned`, and runs the gate. It uses the present `commit`, `input`, `gate`, and `refused`.
- `refused` already proves that nothing was pushed. Each case that asks also needs the reason `destroys_data`, and the
  name of the file in the text.
- Each case that passes needs status 0, and the condition `data` with `ok: true`.
- To run many forms in one test, change the one migration with a new commit for each form. Do not push between two
  forms that ask. For a form that passes, use an action that does nothing (`["true"]`), so that the base stays.
- AC1, AC2, and AC9 are the first tests. AC3 to AC8 are guards.

| Criterion | Before the code |
|---|---|
| K35-AC1, K35-AC2 | Fail, because the gate asks |
| K35-AC9 | Fails, because the text names both files |
| K35-AC3 to K35-AC8 | Pass, and must still pass after it |

Run `mix test test/koba/gate_test.exs`. Keep the list of the failed tests for the evidence.

A guard that passes before the code does not prove that it guards the new rule. So do change 4 too.

### 2. The text of a safe file

A helper `only_new_things($file)` in `priv/work/gate.pl` says yes or no:

1. The change adds the file: `git diff --name-only --no-renames --diff-filter=A -z $base...$commit` names it.
2. It reads the full file with `git show $commit:$file`. It does not use the lines of the difference, because the present
   pattern leaves out a line that starts with `++`.
3. It checks the start: `defmodule`, a name, `do`, then `use Ecto.Migration` and the end of that line.
4. It reads the rest one time, from left to right, with `\G` and `/gc`. Each step takes one of these: space, a comment,
   a string on one line, an atom, the name of an option, a number, a simple sign, or a word. All other text means no.

Do not take out comments or strings first. A comment with `"`, or the character `?"`, then moves the start of a string
and can hide a command.

Rules for the parts:

- Look for `"""` before a string. A string has no `\`, no `#{`, and no new line. A `#` without `{` is good.
- The simple signs are `(`, `)`, `[`, `]`, `{`, `}`, and `,`, and also `%{}`. There is no `.`, `|>`, `&`, `@`, `?`, `~`,
  `'`, `=`, or `;`.
- The known words are the list in decision 3 of the spec, and nothing more.
- A private function without arguments is `defp name do`, `defp name, do:`, or the same with `()`. Read its name in the
  same pass, so that a `defp` in a comment or in a string does not count. The call can come before the definition, so
  compare the names at the end.
- A call of this function is only `name` or `name()`, with `,`, `)`, or the end of the line after it. This is
  necessary: a file can define `execute` without arguments and also call `execute "SQL"` of Ecto.

### 3. `sub data`

- For each migration file, get the added lines as today, without the first `+`, and join them with a new line.
- Only in a safe file, replace each `on_delete:`, then space or new lines, then `:delete_all` with one space. The
  space prevents a new word from the two sides. `:delete_all` must end there, so `:delete_all_x` stays.
- Then look for the same words as today in the rest. For a file that is not safe, the result is the same as today.
- Do not change the order of the other rules, the texts, or the proof.

Trap in Perl: do not write `my $x = ... if ...`. The variable then keeps the value of the file before.

Test: `mix test test/koba/gate_test.exs`. All tests pass, also K23-AC19, K28-AC15, and K28-AC17.

### 4. Break the rule on purpose

In a copy outside the repository, change one rule of the helper at a time, and run the tests of the gate. At least one
guard must fail for each of these changes:

| Change in the copy | Test that must fail |
|---|---|
| Each file is safe | AC3, AC4, AC6, AC7 |
| Take out the option and the rest of its line | AC5 |
| A string can have `#{}` | AC6 |
| A string can have `\` | AC7 |
| A file in the base can be safe | AC7 |
| A call of a private function can have arguments | AC6 |

If no test fails, add the missing case. For the last row, AC6 needs a case with `defp execute, do: nil` and
`execute "SQL"`.

### 5. The evidence

`evidence/k35/NOTES.md` has the failed tests before the code, the results of change 4, and the table of the migrations
of Koba. For the table, run the old and the new `gate.pl` on each migration, each one as a new file in an invented
repository, with the action `true`. The expected result, from a trial of the rule in this step:

| Result | Migrations |
|---|---|
| Asked before, passes now | `create_tasks`, `create_plans`, `create_work_questions`, `create_sessions`, `create_computers` |
| Asks before and now | `clear_cached_reads`, `add_linear_tickets`, `read_pulls_again`, `create_task_telemetry`, `create_work_attempts` |
| Passes before and now | the other 10 |

### 6. The documents and the checks

- `CHANGELOG.md`, under `## [Unreleased]` and `### Fixed`: the gate does not ask about lost data for a migration that
  only makes new tables, and it still asks when it is not sure.
- `scripts/test_times.txt`: change the line of `gate_test.exs` only if its time is clearly longer.
- Run `mix precommit`, and then `mise run verify`.
- Step 16 moves the lines of the changelog to the next free patch version, and changes `mix.exs`. If this version is not
  `0.26.1`, correct it in the spec and in `docs/specs/README.md`.
- After the release, set the state in the spec and in `docs/specs/README.md`, and update `docs/project-board.md` when it
  needs it.

## Risks

- A wrong "safe" is the only dangerous error. It lets a push go on without a question. So each unknown text means no.
- A wrong "not safe" gives only a question that is not necessary, as today.
