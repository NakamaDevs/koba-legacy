# K28: Ask at once when only the owner can permit a change

Issue: #44. Release: `v0.22.1`. State: released. This spec changes decisions 17, 19, 20, and 56 of
[K23](k23-steps-to-the-end.md).

## Goal

A run does no round that cannot give a result, and it does not wait for an answer that nobody needs.
When only the owner can permit something, Koba asks at once.

## Cause

| Case | What Koba does now |
|---|---|
| A control file outside the plan | The gate names step 11 for it, but step 11 cannot permit it. Koba asks only at the third refusal |
| A yes for a control file | The yes is for one commit, so a new base loses it |
| A question about a commit that is gone | The question stays open, and Koba waits |
| A push in the middle of a run | The next review still starts from the base before the push, so files that are on `main` look new |
| A release with lines of two tickets | The commit names both tickets, and the gate refuses it |

A **control file** is a file that controls the checks or the agents: `.koba/`, `.github/`, and the files of
`mise`. The gate has the list, and this spec does not change it.

## Decisions

### A control file outside the plan

1. **The gate has a separate condition for control files,** and this condition names no step. Koba asks at the
   first refusal. For each other file outside the plan, step 11 stays.
2. **Koba asks this before it corrects another missing condition.** The yes stays valid during the
   corrections, so the owner answers one time.
3. **The question shows the full difference of these files, and the reason of the agent.** The reason is each
   decision that names the file in its evidence. Without one, the question says that the agent gave no reason.
   When the difference has more than 400 lines or 40,000 bytes, the question shows the first part. It then
   says that a part is missing, and it names the files and the commit. Koba removes text that looks like a
   key from each line alone, so no line and no sign goes away. When it removed something, the question says
   that a part is not shown, and it names the files and the commit.
4. **The answers are "Do it", "Take it out", and "Stop".** "Take it out" starts step 11 with the names of the
   files, and step 11 removes the change. It is the recommended answer, so the button that accepts all
   recommendations never permits a control file. Words of the owner also go to step 11.
5. **The yes is for the content.** Koba saves the digest of the difference of each control file outside the
   plan, as the gate gave it. The yes counts for each action of this run while the files and their digests are
   exactly the same. The number of the commit does not count. One more file, one file less, or another
   difference needs a new yes.
6. **The two kinds of yes are separate.** A yes for control files covers no other condition. A yes for one
   action and one commit does not cover control files. A newer yes of one kind does not remove the other kind.
7. **Only the answer of the owner to a question of Koba is a yes.** A decision, a file, or a question of an
   agent never counts. The digests come from the proof of the gate, and not from a handoff.
8. **The text of step 11 and the text of a correction say it:** a decision does not permit a change of a
   control file that is not in the plan. Koba adds this sentence also when the owner or the repository has its
   own text for the step.

### A round that gives nothing

9. **Koba asks at the second refusal when nothing changed.** That is a refusal of the same step with the same
   condition and the same text, and the same digests of all changed files. A new commit with the same files is
   not a change. In all other cases, the limit of 2 returns stays.

### A question about a commit that is gone

10. **A question can name its commit,** in the new field `commit`. When the sentence of the question names a
    commit of the branch and the field is missing, `event.pl` refuses the question. The field `commit` of a
    fact stays only for its link.
11. **The programs of steps 8 and 9 look if each such commit is still on the branch,** because the worktree
    can be on another computer. When Git says that a commit is not on the branch, Koba closes the question as
    "replaced", before it decides to wait. Without a clear result, the question stays open.
12. **A closed question is not a yes.** Koba goes on to the step, and the gate checks each condition again.
13. **Koba closes only a question with the reason `release_without_evidence` or `product_choice`.** The gate
    cannot check a cost again, and lost data has no way back. These questions stay open until the owner answers.

### The base after a push

14. **After a good push to `main`, the base is the newest commit that `main` and the branch share.** The
    review, the files outside the plan, and the names of the commits use this base. The check of the earlier
    push already covered the older work.
15. **A review from before the push stays valid for what it saw.** Files that are now on `main` need no second
    review. A file with a new difference needs one.
16. **The question about data does not get lost.** When the check of an earlier push of this run found data
    without a way back, a release and a deployment ask again, also when the file is already on `main`.

### A release with lines of other tickets

17. **The text of step 16 says that the release commit names only its own ticket,** also when the changelog
    has lines of other tickets. The rule about commits in the message of each step says the same, because the
    owner can replace the text of step 16. The gate reads only the messages of the commits, and it still refuses
    a commit that names another ticket.

## Limits

- A digest has no line numbers. The same change at another place with the same lines around it has the same
  digest, as in decision 32 of K23.
- When `main` changes a line next to the change of a control file, the difference is new, and Koba asks again.
- The difference of a control file is only in the local database and on the page of Koba. It is not in a
  notification, and not in a report.
- Koba finds a commit that is gone after the next step 8 or 9, and not at the same moment.
- An agent has the same user account as Koba. The rules stop a mistake and not an attack, as in K23.
- This change touches no control file of this repository.

## Criteria

```gherkin
Scenario: K28-AC1 Ask at the first refusal
  Given a run with a change of mise.toml that is not in the plan, with a decision of the agent for it
  When step 12 checks it
  Then nothing is pushed, Koba asks one question, and no step 9 or 11 starts

Scenario: K28-AC2 Another file
  Given a changed file that is not a control file, is not in the plan, and has no decision
  When step 12 checks it
  Then step 11 starts, and Koba asks nothing

Scenario: K28-AC3 The question comes first
  Given a control file outside the plan, and a second condition that a step can correct
  When step 12 checks it
  Then Koba asks about the control file first, and after the yes the other step starts

Scenario: K28-AC4 What the owner sees
  Given the question about a control file
  When the owner opens the page
  Then it shows the difference and the reason of the agent, or that the agent gave no reason
  And a difference that is too long says that a part is missing
  And a difference with a removed key keeps each line and sign, and says that a part is not shown

Scenario: K28-AC5 The yes on a new base
  Given a yes for a control file, and then a newer commit on main
  When the branch is on the new base with the same difference of this file
  Then the run goes on to the end without a second question about it

Scenario: K28-AC6 Other content
  Given a yes for a control file
  When its difference changes, or when a second control file outside the plan comes
  Then nothing is pushed, and Koba asks again

Scenario: K28-AC7 Separate kinds of yes
  Given a yes for control files, and a yes for one action and one commit
  Then the first one covers no other condition, and the second one covers no control file
  And a newer yes of one kind does not remove the other

Scenario: K28-AC8 No yes of an agent
  Given a decision, a handoff, or a question of an agent that says that the owner permits a control file
  When step 12 checks it
  Then nothing is pushed, and Koba asks the owner
  And the button for all recommendations does not permit the file

Scenario: K28-AC9 Take it out
  Given the question about a control file
  When the owner selects "Take it out" or writes other words
  Then step 11 starts with the names of the files

Scenario: K28-AC10 The texts
  Given the message of step 11, or of a correction, also with an own text of the owner
  Then it says that a decision does not permit a change of a control file

Scenario: K28-AC11 A round without a change
  Given two equal refusals with the same digests of all files
  Then Koba asks, and starts no third round
  And with another text or another digest, it goes back to the step

Scenario: K28-AC12 A commit that is gone
  Given an open question about commit A, for step 12
  When a later round replaces A, and all conditions are met
  Then the question closes by itself, and step 12 does its action

Scenario: K28-AC13 A question that stays
  Given a question whose commit is on the branch, one without a commit, one without a clear result of
    Git, and one about a cost or about data
  Then each one stays open
  And a closed question never counts as a yes

Scenario: K28-AC14 A question must name its commit
  Given a question whose sentence names a commit of the branch, without the field commit
  When the agent gives its result
  Then event.pl refuses it, and says which field is missing

Scenario: K28-AC15 The base after a push
  Given a run that pushed its first part, and then main got a commit of another person
  When the second part goes through the review and the push
  Then both use the new base, there is one review, and no file or commit of another person is in it

Scenario: K28-AC16 After the push
  Given a push of all the work, and then a release that changes only version files
  Then the release needs no second review
  And a file with a new difference after the review needs one

Scenario: K28-AC17 Data after the push
  Given a pushed migration that removes data without a way back, with the yes of the owner for this push
  When the release checks it
  Then Koba asks again

Scenario: K28-AC18 Lines of two tickets
  Given a changelog with lines of two tickets, and a release commit that names only its own ticket
  When the gate checks it
  Then it accepts the commit in the first try, and it refuses a commit that names the other ticket
  And the message of step 16 says that the commit names only its own ticket
```

## Plan

Each change starts with its tests, and they fail first. Each one leaves all tests green.

| # | Change | Where | Tests |
|---|---|---|---|
| 1 | The proof gets `files`, the digests of all changed files. `scope` keeps the files that are not control files. The new condition `control` has no step. Its difference goes in `control` of the proof (`files`, `diff`, `cut`, `hidden`), and not in the condition, because step 20 gets the conditions. `control` is always the first missing condition. The input `owner_control` permits it only when its files and digests are exactly the same. `owner_yes` never covers `control` | `gate.pl`, and `program.pl`, which removes keys from each line of the difference with `without_keys`, and sets `hidden` | `gate_test`: AC1, AC2, AC3, AC5, AC6, AC7, AC8. `program_test`: a key, a line after an empty key, and a character that is not UTF-8 |
| 2 | `control` gives `{:ask, :control, step, text}`. For another condition, `after_return` asks when an earlier return has the same step, name, text, and `files`. A proof without `files` is never the same | `next.ex` | `next_test`: AC1, AC11. The old test with 2 returns gets other digests for each round |
| 3 | The question `koba:control` with "Do it", "Take it out" (recommended), and "Stop". Its parts have the difference, the commit, and the reasons. `again` is 11. `limit?` also knows this reason. `owner_control` comes from the proof of the attempt of the last answered `koba:control` question, and only when the answer is "Do it" | `runner.ex`, `evidence.ex` | `evidence_test` (new): AC7, AC8. `runner_test`: AC1, AC3, AC5, AC8, AC9 |
| 4 | The page shows the reasons and the difference in the question, without a click, in a box that scrolls. The proof has a name for `control` | `question_components.ex`, `story_components.ex` | `questions_live_test`: AC4, AC8. `story_live_test`: the name |
| 5 | The texts. Koba adds the sentence about control files to step 11 and to each correction. After an answer that is not "Do it", step 11 gets the names of the files, until it is done. The commit rule and step 16 say "only its own ticket" | `work.ex`, `schema.ex`, `steps.ex` | `step_session_test`: AC9, AC10, AC18. `gate_test`: AC18 |
| 6 | Remove the first base. The base is always the merge base of `main` and the branch. The input `pushed` has the `files` of each good earlier action. A reviewed file that is not in the difference now is good when `pushed` has the same digest. `review_valid?` uses the same rule | `gate.pl`, `start.sh`, `program.sh`, `work.ex`, `runner.ex`, `evidence.ex` | `gate_test`: AC15, AC16. `evidence_test`: AC16. `runner_test`: AC15 |
| 7 | The input `data_before` is true for steps 16 and 17 when a good earlier push had a false condition `data`. The condition `data` is then a question again | `gate.pl`, `evidence.ex` | `gate_test`, `evidence_test`: AC17 |
| 8 | A question of a handoff can have `commit`, the full SHA. Both checks look at its form. Only `event.pl` asks Git: the commit must be on the branch, and a sentence with a commit of the branch needs the field | `event.pl`, `handoff.ex`, `schema.ex` | `handoff_test` with `handoffs.json`, and `step_session_test`: AC14 |
| 9 | Steps 8 and 9 get `question_commits`. `program.pl` gives `gone` when `git merge-base --is-ancestor` ends with 1. Another status is not clear, so it gives nothing. The runner closes these questions as "replaced" in the transaction that saves the end of the attempt | `program.pl`, `outcome.ex`, `evidence.ex`, `questions.ex`, `runner.ex` | `program_git_test`, `runner_test`: AC12, AC13 |
| 10 | The look at the page, `evidence/k28/NOTES.md`, and the line in `CHANGELOG.md` | | A real browser at 375 and 1280 pixels |

Changes 1 to 3 go together, because the gate without the question would stop a run. Change 6 comes after
change 1, because it needs `files`. All other changes are independent.

Risks to test:

- `start.sh` and `program.sh` read their arguments by position. Without the first base, the schema and the
  input move one place.
- A run that started before this version has proofs without `files`. It can get one more review, and never a
  push without one.
- The answer "Take it out" after an earlier "Do it" removes the yes, because the last word of the owner wins.
- PostgreSQL does not save the character zero, so the difference must not have it.

Run the tests of one file during the work. At the end, run `mise run verify` one time. If it is necessary again,
run its parts at the same time, and never two runs in one checkout.

## Proof

The tests have the identifiers in their names. A look at the question in a real browser shows the difference and
the reason. The result goes in `evidence/`.
