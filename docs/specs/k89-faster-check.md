# K89: Remove the tests of low value, and make the complete check two times faster

Issue: [#153](https://github.com/NakamaDevs/koba/issues/153). Release: the next one. State: in work.

## Goal

The complete check, `mise run verify`, takes 4 minutes or less, and each test that stays protects something that a
person uses. A complete check that passed for one content does not run again for the same content. The owner asked
for this on 2026-12-29. [K32](k32-faster-tests.md) made the check faster before, with the same tests.

## Measured first

The owner measured on 2026-12-29, on a computer with 10 cores. Other work ran, so these are not the times of K89-AC2.

| What | Value |
|---|---|
| One `verify` with less load | 9 minutes |
| Two `verify` at the same time | 14 minutes, and 3 tests failed at a time limit |
| Test files that are not parallel (`async: true`) | 127 of 211. In one part they used 615 of 798 seconds |
| The 4 slowest files in `scripts/test_times.txt` | 56 % of the seconds |
| Tests | 1,756. A search of the text found 125 that look weak |
| Fixed waits in the test lines | 17 |
| Complete checks for one ticket | Step 9, again after the commit of the version, and again before the push |

## Decisions

1. **A weak test is removed. It gets no switch.** A switch makes two kinds of complete check, and nobody knows which
   one passed. A test of one of these four kinds can go, after a person or an agent read it:
   - it tests the words of a document or of a source file;
   - it tests a small detail of a page, and no function depends on this detail;
   - it repeats another test;
   - it tests the inside of a module, and a test of the behavior covers the same code.
2. **A test stays when it protects a behavior, a permission, a secret, or data.** The number of tests is not a goal.
3. **A break on purpose is the proof.** For each group of removed tests, the evidence names the behavior. Then it names
   the test that still covers it and one break of the code that makes this test fail, or it says why nobody needs
   the behavior. A break is done one time, and its result is recorded. It is not a part of `verify`.
4. **Removal comes first, then speed.** The slow files are then smaller, and nobody makes a weak test parallel.
5. **One command measures the start and the end.** It writes the time of the complete check, of each part, and of
   the 20 slowest files, three times, with the load. It does not count a run when it sees another complete check.
6. **No test file needs more than 60 seconds.** A slower file is split, or its tests become parallel, each with its
   own database and its own processes. A file that stays slow, or that is not parallel and has a line in
   `scripts/test_times.txt`, has its reason in a file of the repository.
7. **A test waits for an event.** A fixed wait stays only where the test proves that nothing occurs, with its
   reason in the same list.
8. **The content is the tree of Git.** The program of the checks records the tree of the commit when the worktree is
   clean. Before a check, the gate reads the tree from Git again. An equal tree and a status 0 make the record valid.
   The text of an agent changes nothing. The records stay outside the worktree.
9. **The commit of a version runs less.** When Git shows that only `CHANGELOG.md` and the line of the version in
   `mix.exs` changed after a valid record, these run again: the check of secrets, the static check, and the tests
   that read one of these two files. A test proves that the list of these tests is complete. Any other change makes
   all checks run.
10. **The push uses the same rule.** The `pre-push` hook runs `mise run verify`, and `verify` does not run a check
    again that has a valid record for the tree. Without a record, all checks run.
11. **A failed test does not start again by itself.** The static check and the check of the assets keep their one
    new attempt after a temporary failure, with one record for each attempt, as now.
12. **This spec replaces one limit of K32:** the number of tests can go down. `evidence/k32/` does not change.

## Limits

- No check of `verify` becomes optional, and no test is skipped or excluded by a tag.
- A red check stops the work. A record with a status other than 0 is never valid.
- A program that has the rights of the user can write a false record. This spec does not protect against that. It
  protects against a result that an agent only claims.
- PostgreSQL needs no restart. Three complete checks and Koba together still need fewer than 97 connections
  (K32-AC3), also when the number of parts changes.
- The tests never use the real repository, the database `koba_dev`, port 4150, or `~/.koba` (K32-AC8).
- `mise.toml` and `.pre-commit-config.yaml` are control files. The plan must name each change to them.
- [#155](https://github.com/NakamaDevs/koba/issues/155) decides when the complete check runs. This spec does not.
- Koba makes the commits. If one step gives one commit, the evidence has one line for each part in place of one
  commit for each part.

## Criteria

```gherkin
Scenario: K89-AC1 One command measures
  Given the command of the measurement, with a false complete check
  When it runs
  Then it writes three runs to evidence/k89, each with the seconds of the complete check and of each part,
    the 20 slowest files, the number of tests, the failures, the load, and the status
  And it does not count a run during which another complete check ran on the computer

Scenario: K89-AC2 Two times faster
  Given three runs of the start and three runs of the end in evidence/k89, from the same command and computer
  When the medians are compared
  Then the end is at most half of the start, and each run has the status 0
  And the end is 240 seconds or less, or the notes give the measured limit and its cause

Scenario: K89-AC3 Each removed test has a reason
  Given the names of the tests of the start and of the end
  When they are compared with the list of removed tests in evidence/k89
  Then each name that is gone is in one group of the list, and no other name is gone
  And each group names the behavior, and the test that covers it now or the reason that nobody needs it
  And each test that the list names as cover is in the names of the end

Scenario: K89-AC4 A break on purpose
  Given a group of removed tests that has a cover
  When the evidence of its break is read
  Then it names the changed line of the code and the cover test that failed with it

Scenario: K89-AC5 Numbers before and after
  Given the evidence
  When it is read
  Then it has the number of tests and the seconds of the start, of the end, and after each part of the work

Scenario: K89-AC6 No slow file without a reason
  Given the seconds of each test file in the last run of the end
  When a file needs more than 60 seconds, or is not parallel and has a line in scripts/test_times.txt
  Then the list of reasons has this file with a reason

Scenario: K89-AC7 No fixed wait without a reason
  Given all files in test/
  When a line waits for a fixed time
  Then the list of reasons has this line with a reason

Scenario: K89-AC8 Ten runs under load
  Given the tests of K68-AC4, K32-AC4 and K46-AC2, and a program that uses all cores
  When their files run 10 times one after the other
  Then each run has 0 failures, and the evidence has the load of each run

Scenario: K89-AC9 The same content
  Given a record with the status 0 for a tree, and a clean worktree with the same tree
  When the gate or the pre-push hook asks for the complete check
  Then no check runs again, and the answer names the record and the tree
  And with a changed file, a tree that Git does not confirm, or a status other than 0, all checks run

Scenario: K89-AC10 The commit of a version
  Given a valid record, and then a commit that changes only CHANGELOG.md and the line of the version in mix.exs
  When the gate asks for the complete check
  Then the check of secrets, the static check, and the tests that read these two files run
  And the other tests do not run, and the record names the tree of the passed check
  And one more changed line in another file makes all checks run

Scenario: K89-AC11 The tests that read the version
  Given a test that reads CHANGELOG.md or mix.exs of the repository
  When it is not in the list of decision 9
  Then a test fails and names it

Scenario: K89-AC12 Red stays red
  Given a test that fails
  When the complete check runs
  Then the status is not 0, the failed test did not start a second time, and no valid record is written
  And each new attempt of another check has its own record
```

## Proof

The tests have the identifiers in their names. `evidence/k89/` has the runs of the measurement, the names of the
tests of the start and of the end, the list of removed tests with their breaks, and the ten runs under load. A test
reads these files for K89-AC2, K89-AC3, K89-AC4, K89-AC5, and K89-AC8, as K32 does. The measured runs occur one
time, on a computer without another complete check. No page changes, so no look in a browser is necessary.
