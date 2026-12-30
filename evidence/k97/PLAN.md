# K97: the plan

Spec: [K97](../../docs/specs/k97-step-8-without-the-two-failures.md). Issue: #164. Base: `6fb1e4d`.

No module in `lib` and no line of `priv/work/program.pl` changes. Only `test/koba/program_git_test.exs` gets tests.
All tests are in the part `describe "step 8"`, and they start the commit program with `run(context, "koba:commit", ...)`.

## Changes in order

1. **The moved file (K97-AC1).** Divide the present test `K23-AC63` into two tests. The first test has the name
   `K23-AC63 K97-AC1`. It keeps the `git mv` part, and it gets two new lines: the commit shows the move
   (`git show --name-status -M HEAD` has `R100 a.txt b.txt`), and the status is not 20, the status that asks for a
   correction session.
   Test: `mix test test/koba/program_git_test.exs`.
2. **The removed file (K97-AC2).** The second test has the name `K23-AC63 K97-AC2`. It keeps the `git rm` part with
   the file that is not staged, and it gets one new line: the commit shows the removal (`D b.txt`).
   Test: the same command.
3. **The empty `MISE_JOBS` (K97-AC3).** A new test `K97-AC3` uses a `pre-commit` hook as the present test "a hook of
   the repository can refuse the commit" does. The hook is `env | grep -q '^MISE_JOBS=$' && exit 1; exit 0`. The test
   helper gives no `MISE_JOBS` to the program. The test wants status 0 and a new commit.
   Test: the same command.
4. **The red proof.** The three tests pass on the base, because `v0.32.2` has the corrections. So show each test red
   one time against the old program, and then put the file back:
   - for 1 and 2: `priv/work/program.pl` from before `dd2fb32`, as step 2 did;
   - for 3: put `local $ENV{MISE_JOBS};` in place of `local %ENV = %ENV;` in `priv/work/program.pl`.
   If test 3 stays green with this change, the commit program does not use that part. Then say this in the notes, and
   keep the test as a guard. `git diff --exit-code priv/` must be empty after the proof.
5. **The texts.** One line under `## [Unreleased]`, part `Changed`, in `CHANGELOG.md`. The notes of the red proof in
   `evidence/k97/NOTES.md`.
6. **The gate.** `mise run verify:related`, and then `mise run verify`, each in a tab.

## Not in this plan

- No page changes, so no look in a browser and no SaladUI component.
- K97-AC4 has no test. After the release and 5 more runs of step 8, somebody reads `/runs-review` of the real Koba and
  puts the result in `evidence/k97/`.
