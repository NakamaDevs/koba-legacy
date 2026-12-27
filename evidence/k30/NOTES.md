# Evidence for K30: keep the Git commands of the tests out of the real repository

Date: 2026-12-26. The code of this change, before its commit, on macOS with 10 cores. All runs were in a scratch
clone without a remote, and never in the real repository or in a worktree of it. Other work ran on the computer
at the same time, so each time has some noise.

## Before the change

The new tests ran on the old code, and they failed:

- K30-AC1: `git branch`, `git worktree add`, `git commit`, `git remote add`, and `git config` all worked in a
  folder without `.git`. They changed the outer repository of the test.
- K30-AC2: with the variables of a hook, the fixture used the outer repository.
- K30-AC3: the helper with `sh` wrote to the outer repository. The search found 18 files.
- K30-AC4 and K30-AC5: the folder of the run did not exist, and nothing looked for a repository.
- K30-AC6: the pool had 20 connections.

## The size of the pool

Both halves of the tests ran at the same time, with the new code and only another pool. The time is for the
slower half, in seconds.

| Pool | First run | Second run | Result |
|---|---|---|---|
| 20 | 525 | 526 | The tests pass, except K30-AC6, which wants 8 |
| 8 | 535 | 560 | The tests pass |
| 4 | 518 | 522 | `K1-AC4` in `restart_test.exs` failed in both runs |

One more test failed in each of these runs, also with 20: `K2-AC5` needs the built stylesheet, and these runs
did not build it. It passes in each complete run below.

The times show no clear effect of the size: 4 was the fastest, and 8 was 2 % to 7 % slower than 20. Alone,
`restart_test.exs` failed 6 of 6 times with 4, and passed 6 of 6 times with 8. With 5, 6, and 7 it passed 3 of 3
times each. These three sizes had no complete run. The size is 8, so that this test has some free connections.

## Complete runs at the same time

Each run is a complete `mise run verify`, and all started at the same time in the same clone. A look at
`pg_stat_activity` each second counted the connections.

| Runs | Result | Time | Most connections, all together |
|---|---|---|---|
| 2 | Both exit 0, 693 tests each, 0 failures, none skipped | 576 s and 595 s | 63, with 20 of another test run |
| 3 | All exit 0, 693 tests each, 0 failures, none skipped | 573 s, 574 s, and 578 s | 63: 48 of the tests, and 14 of Koba |

- One complete run before the change had 682 tests and took 525 s. The 11 new tests make 693.
- The log of PostgreSQL has no "too many clients already" in the time of these runs, and the runs have none.
- The refs, the worktrees, the configuration, and the status of the clone were the same before and after.
- The checkout got no folder `tmp/`.

`mix precommit` in the clone, with the same files: 693 tests, 0 failures.

## After the review, on the base with K29

The branch and `main` with 0.23.0 came together in a new scratch clone without a remote. `CHANGELOG.md`,
`README.md`, and `docs/specs/README.md` had conflicts, and the lines of K29 and K30 of both sides stayed.

- The search of K30-AC3 first found `test/koba_web/api_test.exs`. There, `K29-AC15` started its false `git` by
  its name. In the clone, the test got these two lines in place of `System.cmd("git", ["status"])`:

  ```elixir
  for name <- ~w(git gh), do: assert(System.find_executable(name) == Path.join(bin, name))
  System.cmd(Path.join(bin, "git"), ["status"])
  ```

- The search permits `sh` only in `test/support/api_fixture.ex`. It still found `sh` in another new file, and
  `git` in the permitted file.
- Two complete `mise run verify` at the same time: 738 tests each, 0 failures, none skipped, 567 s and 568 s.
  The refs, the worktrees, and the configuration of the clone stayed the same, and it got no folder `tmp/`.
  The logs show the end of each task without an error. The exit status itself was not recorded.

## The move to the base with K29

The branch must move to `main` with 0.23.0 before the push. Step 6 (`koba:base`) does this move, because only
this step can make commits for it. The rebase was tried in a new scratch clone. Both commits have conflicts:

1. The first commit: `CHANGELOG.md`, `README.md`, and `docs/specs/README.md`. Keep the lines of both sides. The
   lines of K30 stay under `Unreleased`, above 0.23.0. The next free number is K31.
2. The second commit: only the line of K30 in `docs/specs/README.md`. Keep the line of K29, and `v0.23.1` for
   K30.
3. Then `test/koba_web/api_test.exs` needs the two lines above. Without them, the search of K30-AC3 fails.

With these corrections, two complete `mise run verify` at the same time in the clone ended with status 0: 738 tests
each, 0 failures, none skipped, 600 s and 604 s. The commit, the refs, the worktrees, the configuration, and the
status of the clone stayed the same, and it got no folder `tmp/`.

Then `koba:base` stopped at these conflicts on the branch, as expected. The correction of step 6 did the same move
on the branch, with the three points above.

## Limits

- Some tests start a program of Koba, or a false agent, that uses Git by itself. Koba removes the `GIT_`
  variables there, so only the place of the temporary folder protects these commands. K30-AC5 is for this.
- The search of K30-AC3 finds the usual ways to start Git. It cannot find each possible way.
- A run that a person stops with a signal can leave its folder in the temporary folder of the computer. This was
  also so before.
- No page changed, so there was no look in a browser.
