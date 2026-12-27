# K30: Keep the Git commands of the tests out of the real repository

Issue: #59. Release: `v0.23.1`. State: released.

## Goal

A Git command of a test can never use the real repository. Two test runs in one checkout do not disturb each
other. Test runs leave free connections of PostgreSQL for Koba.

## Cause

1. The tag `:tmp_dir` of ExUnit gives each test a folder in `tmp/` of the checkout. The path is the same in
   each run, and ExUnit removes the folder first. So one run removes a folder that another run uses.
2. Without a `.git` in its folder, Git looks in the folders above, and it finds the real repository. In this
   way, a test made two branches and two worktrees there.
3. Each half of a test run holds two connections of PostgreSQL for each core: 40 for one `mise run verify` on
   a computer with 10 cores. The server permits 100, and Koba uses the same server. So a few runs at the same
   time stop the work of Koba with "too many clients already".

## Decisions

1. **Each test gets a new folder in the temporary folder of its run, outside the checkout.** An own setup
   replaces the tag `:tmp_dir`, and the tests still get `tmp_dir`. The path is the real one, without symbolic
   links.
2. **`Koba.GitFixture` lets Git look only in the folder that the test names.** It sets
   `GIT_CEILING_DIRECTORIES` to the parent of this folder, because Git ignores a ceiling that is the folder
   itself. It also removes all other `GIT_` variables.
3. **Each helper that starts Git uses this protection,** also a helper that starts Git with `sh`.
4. **`test_helper.exs` sets a ceiling for the whole run,** for a Git command that does not use the helper. It
   still removes the `GIT_` variables that a hook gives.
5. **The run stops before the first test when its temporary folder is in a Git repository.** The code of Koba
   removes the `GIT_` variables from its own Git commands, so only the place of the folder protects them.
6. **The pool of the tests has a fixed size,** and it does not grow with the number of cores. It is
   8: the tests are not clearly slower than with 20, and with 4 a test of a restart fails. PostgreSQL needs no
   restart, and its limit stays the same.
7. **No test becomes weaker, and none is skipped.** Only the place of the folders and the size of the pool
   change.

## Limits

- The change is only in the tests and in `config/test.exs`. The code in `lib` and `priv` stays the same.
- No control file changes: not `mise.toml`, not `.koba/`, and not `.github/`.
- The temporary folder goes away at the end of the run, also after a test that failed.
- The branches `feat/GH-5-five` and `feat/GH-6-six` and their worktrees stay. A person removes them later.

## Criteria

```gherkin
Scenario: K30-AC1 A folder without .git
  Given an outer repository that the test makes, and in it a folder without .git
  When Koba.GitFixture runs git branch, git worktree add, git commit, git remote add, and git config there
  Then each command fails, and Git says that the folder is not in a Git repository
  And the outer repository keeps its refs, its worktrees, and its configuration

Scenario: K30-AC2 The variables of a hook
  Given GIT_DIR, GIT_WORK_TREE, and GIT_INDEX_FILE that point to the outer repository
  When Koba.GitFixture makes a repository and a commit in another folder
  Then the commit is in the new repository, and the outer repository has no change

Scenario: K30-AC3 All helpers
  Given the outer repository, and a folder without .git in it
  When a helper that starts Git with sh runs there
  Then it fails, and the outer repository has no change
  And no file in test/ starts Git without Koba.GitFixture, or uses the tag :tmp_dir

Scenario: K30-AC4 Two runs at the same time
  Given two runs of the same test in one checkout
  When each one makes its folder, and one of them removes its folder
  Then the two folders are different and outside the checkout, and the other folder is still there

Scenario: K30-AC5 A temporary folder in a repository
  Given a temporary folder that is in a Git repository
  When a test run starts
  Then it stops before the first test, and the message names the folder and the cause

Scenario: K30-AC6 Free connections for Koba
  Given a computer with any number of cores
  When three complete mise run verify and Koba run at the same time
  Then the pool of the tests has its fixed size, and all connections together stay below 100
  And no run and no Koba gets "too many clients already"
```

## Plan

Each change starts with its test, and the test fails first. No control file changes: not `mise.toml`, not
`.koba/`, and not `.github/`. Until change 1 is in place, each full run uses `ELIXIR_ERL_OPTIONS="+S 4:4"`.

1. **The pool.** `test/koba/test_run_test.exs` (new) has K30-AC6: the pool of `Koba.Repo` has the fixed size,
   and six pools and the 10 connections of Koba stay below the 97 that a normal user gets. Then `pool_size` in
   `config/test.exs` becomes 8. Only 7 test modules use the database at the same time, so 8 is a good start.
   Measure one run with 20, 8, and 4, and keep the smallest size that is not slower.
2. **The protection of Git.** `test/koba/git_fixture_test.exs` (new, `async: false`, because it changes
   variables) has K30-AC1 and K30-AC2. Then `Koba.GitFixture.git!/2` gets a private `environment/1`: it
   removes each `GIT_` variable and sets the ceiling to the parent of the folder.
3. **The helpers with `sh`.** The same file has K30-AC3, with a search in all files of `test/`. The search
   permits `sh` only in `test/support/api_fixture.ex` of K29, which starts `bin/koba` and no Git. On the base
   with K29, `test/koba_web/api_test.exs` must start its false `git` by its full path, and not by the name:
   the search finds the name. It also checks that `PATH` gives the false programs. Then
   `Koba.GitFixture.git_input!/3` gives Git a file as its input, with the same protection.
   `Koba.CheckpointFixture.checkpoints!/2` and the test of a missing object in `test/koba/sessions_test.exs`
   use it. The search for `:tmp_dir` still fails until change 5.
4. **The folder of the run.** `test/koba/test_run_test.exs` gets K30-AC4 and K30-AC5. Both start a second
   Elixir, without a database and without a second `mix`. `test/support/folder_fixture.ex` (new) has
   `Koba.FolderFixture.start_run!/0`: it makes the folder with a number of the process and a random part,
   gives its real path, and stops when `Koba.GitFixture.repository?/1` finds a repository there. Only a clear
   "not a git repository" of Git permits the start. It then sets `TMPDIR` and the ceiling of the run.
   `test/test_helper.exs` calls it before `ExUnit.start/0`.
5. **The folder of each test.** `Koba.FolderFixture.folder/1` gives a new `tmp_dir` in the folder of the run.
   In the 17 test files with the tag `:tmp_dir`, `setup {Koba.FolderFixture, :folder}` replaces the tag,
   before each other `setup`. No assertion changes. The search of K30-AC3 now passes.
6. **The proof, the changelog, and the version.** See Proof. `CHANGELOG.md` gets its lines under
   `Unreleased`. The release step sets 0.23.1 in `mix.exs`: 0.23.0 of #43 came first,
   so 0.22.2 would lower the version.

After each change, run its test file and the test files that it touches. After change 5, run `mix precommit`.
No page changes, so no look in a browser is necessary.

## Proof

The tests have the identifiers in their names. They use only an outer repository in the temporary folder, and
never the real one.

For K30-AC4, two complete `mise run verify` also run at the same time in one scratch clone. Both must pass
with the same number of tests as before plus the new ones, with none skipped. The refs, the worktrees, and the
configuration of the clone must stay the same.

For K30-AC6, three complete runs then start at the same time in the scratch clone, while Koba runs. A look at
`pg_stat_activity` each second gives the largest number of connections. Do this only with the small pool, and
only when no other test run is active: with the old pool, three runs stop the work of Koba.

The numbers, and the times before and after, go in `evidence/k30/NOTES.md`.
