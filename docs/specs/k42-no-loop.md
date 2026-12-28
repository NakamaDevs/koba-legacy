# K42: Ask one time about what no test can prove, in plain words

Issue: #97. Release: `v0.28.1`. This spec changes decisions 15 to 17 of
[K23](k23-steps-to-the-end.md) and adds a case to [K28](k28-ask-at-once.md).

## Goal

A run does not repeat a step that cannot give another result. The owner reads full sentences that a person can
understand without the code.

## Cause

| Case | What Koba did |
|---|---|
| A criterion is about a real computer | The gate accepts only a test or a `mise` task, so step 7 could only fail |
| The owner accepts the result in a question | The gate did not read this answer |
| The owner says "Go on" | The count started again, and the same step failed again |
| A criterion needs a later step of Koba | No earlier step could make it true |
| The texts on the page | No rule for the words, a cut at 300 characters or 3 lines, and `<task-notification>` as a message |

## Decisions

1. **Evidence has a new kind, `checked`.** It says what the agent did by hand and what it saw. It needs a criterion.
   It is the word of a model, so it never permits an action by itself.
2. **The gate has a new condition, `results`.** It is there only when a criterion has `checked` and no test, task, or
   result of the owner. It names no step, so Koba asks at once. A criterion with nothing still goes to step 7.
3. **This condition is the last one.** The owner answers after the other corrections, when the files are final.
4. **The yes is for exactly these results and these files.** Another text of a criterion, another result, or another
   digest of a file needs a new yes. A new base keeps the digests. A release can change its version files.
5. **Only the owner can give this yes, on the page.** The API cannot, as for a control file.
6. **The recommended answer is "Accept".** "Check again" as the recommendation would make the circle again. The card
   shows each result above the answers, and not behind a click.
7. **"Check again" or other words go to step 7,** and the session gets the words of the owner.
8. **After "Go on" and the same failure, Koba recommends "Stop"** and says that the owner already said "Go on". A step
   that ended well starts the count again.
9. **Step 3 writes no criterion for an action of a later step of Koba,** such as a comment on the ticket.
10. **Each prompt has rules for the words.** They stay when the owner or a repository replaces the text of a step.
11. **Koba shows the full summary.** It has at most 400 bytes. Only a longer error is cut.
12. **A text that Claude Code writes is not a message of the owner.** The page does not show it, and it does not close a
    question.

## Limits

- A rule in a prompt does not prove that a text is good. Koba does not check the words.
- The texts of old attempts stay as they are.
- Koba cannot see if a test was possible. The review and the owner can.
- The agent still gets only the first missing condition. Issue #79 has this.
- An agent that tests the real system without the builder is issue #81.

## Criteria

```gherkin
Scenario: K42-AC1 A result that no test can prove
  Given a criterion for which step 7 gave `checked`
  When the gate looks at the evidence
  Then nothing is pushed, and Koba asks the owner at once

Scenario: K42-AC2 The yes of the owner
  Given the owner accepted the results
  When the results and the files are the same
  Then the action occurs without another question
  And another result or another file needs a new yes

Scenario: K42-AC3 The order
  Given a file outside the plan and a result by hand
  Then the correction comes first, and the question is the last one

Scenario: K42-AC4 Nothing for a criterion
  Given a criterion without a test, a task, or a result by hand
  Then step 7 starts again

Scenario: K42-AC5 What the owner sees
  Given a question about results
  Then the page shows what each criterion says and what the agent saw
  And the API cannot answer it

Scenario: K42-AC6 The owner does not accept
  When the owner gives other words
  Then step 7 starts with these words

Scenario: K42-AC7 The same failure after "Go on"
  Then Koba recommends "Stop", and shows the full reason

Scenario: K42-AC8 The words
  Then each prompt has the rules for the words
  And a question names what a criterion says, and not its identifier

Scenario: K42-AC9 A text of Claude Code
  Given a `<task-notification>` in the lines of a session
  Then the page does not show it, and no question closes

Scenario: K42-AC10 A long summary
  Then the page shows all of it
```

## Proof

The tests have the identifiers. The look of the page is in `evidence/k42/`.
