# K97: Keep step 8 free of two known failures

Issue: [#164](https://github.com/NakamaDevs/koba/issues/164). Target release: `v0.32.5`. State: in work.

## Goal

Step 8 of a run makes the commit of a ticket. The review of the runs found that step 8 failed 2 times in 1 ticket in
14 days. A Claude session had to correct each failure. That cost 105 seconds of work and $1.41.

The failures had two causes. Koba `v0.32.2` corrected the two causes, before this ticket started
([K23](k23-steps-to-the-end.md), K23-AC61 and K23-AC63). So this spec changes no behavior. It gives each cause a test
of step 8 with its own identifier, and it says how the finding closes.

## Measured first

The base is `6fb1e4d`.

- **Cause 1, a file that Git already moved or removed.** With the commit program from before `v0.32.2`, the test
  `K23-AC63` fails with `fatal: pathspec 'a.txt' did not match any files`. On the base, the test passes.
- **Cause 2, an empty `MISE_JOBS`.** Koba `v0.32.0` gave each program of a step the setting `MISE_JOBS` without a
  value. Mise stops before each task when it sees that. On the base, the program removes the empty setting, and the
  test `K23-AC61` proves this for a check of step 9. No test proves it for step 8.

## Words

The **commit program** is the part of `priv/work/program.pl` that step 8 starts. The **secret scan** is a mise task
that looks for secrets. A Git hook of a repository can start it during the commit. A **correction session** is a Claude
session that Koba starts after a program failed. The **finding** is the entry of the review of the runs for step 8 of
one repository.

## Decisions

1. **No code in `lib` or `priv` changes.** The two causes are corrected. If a new test of this spec fails, that is
   a new defect of step 8, and the correction belongs to this ticket.
2. **Each cause gets a test of step 8 with an identifier of this spec.** The test of the moved file is there, and it
   gets the identifier `K97-AC1` and `K97-AC2` in addition to `K23-AC63`. The empty setting gets a new test of step 8.
3. **The new test uses a commit hook.** The hook fails when `MISE_JOBS` is there without a value. This is what
   mise does, and the test needs no mise and no real secret scan.
4. **The finding closes by the present rule.** Koba marks a finding as corrected after 5 later runs of step 8 in that
   repository without a failure. This spec does not change the rule, and no person closes the finding by hand.

## Limits

- The review of the runs groups failures by step and repository only. A failure of step 8 with a different cause also
  brings the finding back. Then K97-AC4 fails although the two causes are gone, and the new cause gets its own ticket.
- K97-AC4 needs 5 new runs of step 8 on the real Koba. Nobody can prove it before the release.
- The review of the runs has a second finding for the moved file. It is not part of this ticket.
- Nobody checked which version the real Koba has now.
- Nobody checked which hook started the secret scan in the failed runs. This repository starts its checks before a
  push, and not before a commit. K97-AC3 uses a commit hook, because step 8 starts no other program of a repository.

## Criteria

```gherkin
Scenario: K97-AC1 A file whose move is already staged
  Given a file of the ticket that "git mv" moved
  When step 8 makes the commit
  Then the status is 0, the commit has the move, and the worktree is clean
  And the result asks for no correction session

Scenario: K97-AC2 A file whose removal is already staged
  Given a file of the ticket that "git rm" removed, and no other change
  When step 8 makes the commit
  Then the status is 0, the commit has the removal, and the worktree is clean

Scenario: K97-AC3 Step 8 without a value for MISE_JOBS
  Given a commit hook that fails when MISE_JOBS is there without a value
  And Koba has no value for MISE_JOBS
  When step 8 makes the commit
  Then the hook passes, and the status is 0

Scenario: K97-AC4 The finding closes
  Given the real Koba with the release of this spec
  When step 8 ran 5 more times in the repository of the finding
  Then no run failed for one of the two causes
  And the page "/runs-review" shows the finding as "Corrected"
```

## Proof

K97-AC1 through K97-AC3 have tests in `test/koba/program_git_test.exs`. K97-AC4 has no test: after the release,
read the page `/runs-review` of the real Koba, and put the result in `evidence/k97/`.
