# K50: A model for each step, and a better one after a failure

Issue: #103. Release: not released yet. This spec adds to [K23](k23-steps-to-the-end.md).

## Goal

A simple step can use a cheaper model. A failure costs only one try, and the page shows which model did
each try. A report shows what each model costs in each step, so that the owner can compare.

## Decisions

1. **The page "Models" has the settings.** Each step in which Claude can work has one, and the correction of a
   program has one for all steps. The settings are for all repositories.
2. **Without a setting, nothing changes.** Koba then gives no model to Claude Code, and the default of the
   owner applies. The page marks the simple steps (2, 16, and the correction of a program), but it sets nothing.
3. **The names are aliases of Claude Code:** `haiku`, `sonnet`, `opus`, and `fable`. They come from
   `claude --help` (2.1.358) and from the page
   [Model configuration](https://code.claude.com/docs/en/model-config). An alias goes to a new version by itself.
4. **After a failure, the next try uses the model for "After a failure".** Without one, this is the default of
   Claude Code. It applies only to a step that has a setting.
5. **A failure is a result that was not good enough:**
   - the try failed, also after a limit of time or too many errors of the service
   - Koba checked the evidence later, and went back to this step
   - the program of the step failed again after its correction
   - a review found defects after step 11, or the program refused the version of step 16
6. **These are not a failure of the model:** a sign-in that ended, a stop by the owner, a program that did not
   start, and a new review because the files changed. The next try keeps the model of the setting.
7. **A limit of the account first waits, as today.** The same conversation then goes on with the same model. Only
   when the try fails because of it, the next one uses the better model.
8. **A better model stays until the step ends well.** The next round of the step starts with the setting again.
   "Start this step again" also starts with the setting.
9. **Each try keeps two names:** the one that Koba asked for, and the one that Claude Code says in its stream. The
   page shows the second one when it exists. Claude Code can change the model by itself, and then the last name
   counts.
10. **A later review can read only what changed.** This is a setting, and it is off, because of decision 2. Step 10
    then gets the names of the files with another digest than in the last review, the open findings, and what the
    last review said about lost data. The digests of the new review are for all files, as before.
11. **It is a full review in all other cases:** the first one, after "Start this step again", without new checks
    after the last review, and with more than 100 changed files.
12. **The report has one row for each step and model:** runs, tries, failed tries, corrected tries, time, and
    cost. "Corrected" is a try that ended well and was a failure as in decision 5. For step 7, it is also a try
    after which a review found defects. The time is the time of work, without the wait for a limit.
13. **For a try from before this release,** the report takes the model from the index of the sessions (K26). When
    the index does not have it, the row says "Not known".

## Later

- The comparison of 5 runs before and after a change (decision 5 of the issue). It needs the release first.
- A setting for one repository, the full name of a model, and the effort of a model.
- The models of a plan ([K18](k18-planner.md)) and of a report ([K12](k12-tasks.md)). They do not change.
- Another subscription after a limit (#101).

## Limits

- The cost is the calculated cost of Claude Code at API prices. With a subscription, it is not a bill.
- A try can use more than one model, for example in a subagent. Its full cost is in the row of its main model.
- Different tickets are not equally difficult. The report shows numbers, and does not say which model is better.
- A model that the account cannot use stops the run with the text of Claude Code, as today.
- "Check again" for a result by hand (K42) starts step 7 with the setting.

## Criteria

```gherkin
Scenario: K50-AC1 Without a setting
  When a step starts
  Then the command of Claude Code has no model, and the prompt of a review is the same as before

Scenario: K50-AC2 Two models in one run
  Given a model for step 2 and no model for step 3
  Then the command of step 2 has this model, also in the next turns of its conversation
  And the page of the run shows the model of both steps

Scenario: K50-AC3 A better model after a failure
  Given a cheap model for a step
  When its try fails, or when Koba comes back to it because its result was not good
  Then the next try uses the better model
  And the next round after a good end uses the cheap model again

Scenario: K50-AC4 Not a failure of the model
  When the sign-in ended, the owner stopped the step, or its program did not start
  Then the next try uses the same model

Scenario: K50-AC5 The settings
  When I select a model for a step on the page "Models"
  Then the next try of this step uses it, and a run that works now keeps its model
  And Koba does not save a name that it does not know

Scenario: K50-AC6 A later review
  Given the setting for later reviews is on, and a review found defects
  When step 10 starts again after the corrections
  Then its prompt names only the files that changed since then, and the open findings
  And the check before the push still compares all files

Scenario: K50-AC7 The report
  Given tries of two models in one step
  Then the report has a row for each one, with runs, tries, failed, corrected, time, and cost
```

## Proof

The tests have the identifiers. The look of the pages is in `evidence/k50/`.
