# K88: Look for what can go away in each review

Issue: [#156](https://github.com/NakamaDevs/koba/issues/156). Release: the next one. State: in work. This spec adds to
[K23](k23-steps-to-the-end.md) and [K50](k50-model-of-a-step.md).

## Goal

The code, the tests, and the texts must not grow and grow. The owner decided this on 2026-12-29. Each review also looks for
what is not necessary, and the page of a ticket shows how much the ticket added and removed.

## Decisions

**The review (step 10)**

1. **The same session does it.** There is no new step and no new session. Koba adds the rules to the message of the step
   and not to its default text, because the owner or a repository can replace that text.
2. **It looks for four things:** code that nothing uses, a second way to do the same, a test that repeats another one, and
   text that nobody needs.
3. **It looks only at what the ticket added, and at what the ticket made unnecessary.** The full repository is the work of
   [#152](https://github.com/NakamaDevs/koba/issues/152).
4. **A removal is a finding with the part `remove`.** `text` says what can go away. `remove.same` says why the behavior stays
   the same. `remove.guard` says if it takes out or weakens a check of permissions, of secrets, or of a loss of data.
   A finding without `remove` is a defect, as before.
5. **Only the first review looks for removals, and it gives at most 5,** the largest first. A later review looks only at the
   open ones. Without this limit, each round could find a new one, and each round runs all checks again. "Start this
   step again" makes the next review a first one.

**The removal (step 11)**

6. **Step 11 makes one commit with all removals, before it corrects a defect.** It has this permission only when the last
   review has an open removal. Step 8 commits the corrections, as before.
7. **The proof of a criterion stays.** When a test goes away that has the identifier of a criterion, step 11 puts the
   identifier in the test that stays, and names this test in its evidence.

**The checks that stay**

8. **A removal with `guard` is never open.** Koba refuses a result that has both, on this computer and on another one. The
   finding stays on the page for the owner, and no agent removes it. The owner can make a ticket from it.
9. **Steps 7 and 11 get the same rule:** do not remove or weaken such a check, or its only test, to make the code simpler.

**The tests (step 7)**

10. **The message of steps 7 and 11 says when a test is worth its cost:** it protects a behavior that a person or a program
    uses, and it fails when this behavior changes. One test for each behavior is enough. One test can prove more than one
    criterion, and a criterion does not need a test for each of its lines.

**The lines**

11. **`gate.pl` counts the added and removed lines of each file** when it makes the digests, so the numbers and the review are
    about the same commit. It also counts at each push, release, and deployment. Nothing counts when a page opens, because
    after a push the difference from the main branch is empty.
12. **The sum of a ticket has each change one time:** what the earlier pushes took, and what is new after them. A file with
    the same digest as in an earlier push does not count again. An attempt that the owner set aside still counts when
    it pushed.
13. **There are three groups.** The first line that fits decides:

    | Group | Files |
    |---|---|
    | Other | the folders `docs` and `evidence`, Markdown, text, JSON, lock files, and pictures |
    | Tests | a folder `test`, `tests`, `spec`, `specs`, `__tests__`, or `e2e`, and names such as `a_test.exs`, `test_a.py`, `a.test.ts`, and `a.spec.ts` |
    | Code | all other files |

14. **The page of a ticket shows the added and removed lines of each group.** The API, MCP, and the command `koba` give the
    same numbers. Without a count, for example for an older ticket, the page says "Not counted", and not zero.
15. **A growth is large with more than 500 lines of code, or more than 500 lines of tests.** Growth is the added lines
    without the removed lines. Of 180 commits from 2026-12-26 to 2026-12-29, 14 were larger than this.
16. **The review writes the reason of a large growth in one sentence,** in the part `growth` of its result. Koba gives it the
    numbers, and the schema of the result then needs this part. The reviewer writes it, and not the author. When there is no
    good reason, the review also gives a finding. The page shows the reason next to the numbers.

## Not in this ticket

- The look at the full repository that proposes one simplification as a ticket. It is a part of the task of #152,
  which does not exist yet.
- The removal of the old tests of low value. This is #153.

## Limits

- No program can know that a removal weakens a check. The reviewer says it with `guard`, and Koba only enforces the answer.
- No program checks that a reason is good, or that the commit of step 11 has only removals.
- A file that moved counts as removed and added. Its growth is zero. A binary file has no lines.
- The groups come from the names of the files. A test in the same file as the code counts as code.
- Koba does not stop a ticket because it is large.

## Criteria

```gherkin
Scenario: K88-AC1 The first review looks for removals
  Given a repository with its own text for step 10
  When the first review starts
  Then its message asks for the four kinds of removals, with the limit of 5, in the same session

Scenario: K88-AC2 A later review does not look for new removals
  Given a review that gave a result
  When the next review starts, with short reviews on or off
  Then its message does not ask for new removals
  And after "Start this step again", it asks for them

Scenario: K88-AC3 A finding says why the behavior stays the same
  When a review gives a removal without the reason, or without the answer about the checks
  Then Koba refuses the result and names the missing part
  And the page shows a complete removal with its reason

Scenario: K88-AC4 Step 11 removes in its own commit
  Given an open removal
  Then the message of step 11 asks for one commit with only the removals, before the corrections
  And it says that the identifier of a criterion moves to the test that stays
  And without an open removal, step 11 has no permission to commit

Scenario: K88-AC5 A check of permissions, of secrets, or of a loss of data stays
  When a review gives an open removal of such a check
  Then Koba refuses the result
  And the messages of steps 7 and 11 forbid such a removal

Scenario: K88-AC6 When a test is worth its cost
  Given a repository with its own text for step 7
  Then the messages of steps 7 and 11 have the rule for a test

Scenario: K88-AC7 The lines of a ticket
  Given a change with code, tests, and other files
  Then the page shows the added and removed lines of each group
  And the API gives the same numbers
  And a ticket without a count shows "Not counted"

Scenario: K88-AC8 The lines stay after a push
  Given a ticket that pushed its change and then prepared a release
  Then the sum has the change of the push and of the release, each one time

Scenario: K88-AC9 A large growth needs a reason
  Given more than 500 lines of growth in the code or in the tests
  Then the message of the review has the numbers, and its result must have the reason
  And the page shows the reason
  And with exactly 500 lines, no reason is necessary
```

## Proof

The tests have the identifiers in their names. They use synthetic tickets and temporary repositories. Step 7 also looks at the
page of a ticket in a real browser, and puts the result in `evidence/`.
