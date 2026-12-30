# K97: the notes of step 7

Spec: [K97](../../docs/specs/k97-step-8-without-the-two-failures.md). Issue: #164. Base: `6fb1e4d`.

## What changed

Only `test/koba/program_git_test.exs` and `CHANGELOG.md` changed. `priv/work/program.pl` did not change.

| Criterion | Test in `describe "step 8"` |
|---|---|
| K97-AC1 | `K23-AC63 K97-AC1 commits a file whose move is already staged` |
| K97-AC2 | `K23-AC63 K97-AC2 commits a file whose removal is already staged` |
| K97-AC3 | `K97-AC3 makes the commit when Koba has no value for MISE_JOBS` |

On the present program, `mix test test/koba/program_git_test.exs` gave `13 tests, 0 failures`.

## The red proof

Each new test failed one time against an old line of `priv/work/program.pl`. After each proof, the file went back, and
`git diff --exit-code priv/` was empty.

1. The program from before `dd2fb32` (`git show dd2fb32^:priv/work/program.pl`): K97-AC1 and K97-AC2 failed. The
   output was `Git made no commit: fatal: pathspec 'a.txt' did not match any files`, with the status 1.
2. The line `local $ENV{MISE_JOBS} = $ENV{MISE_JOBS};` in place of `local %ENV = %ENV;`: K97-AC3 failed, because the
   commit hook saw `MISE_JOBS` without a value. This is the line that `e5b506a` removed.

## Different from the plan

The plan named `local $ENV{MISE_JOBS};` for the red proof of K97-AC3. With that line, the test stayed green: Perl gives
no `MISE_JOBS` to a child program then. The real old line also assigns the value, and that makes the empty setting.
So the proof used the real old line.

## Not checked

- K97-AC4 needs the release and 5 more runs of step 8 on the real Koba. Nobody checked it in this step.
- No page changed, so no look in a browser was necessary.
