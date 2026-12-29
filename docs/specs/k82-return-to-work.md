# K82. Return to work after an interruption

Issues [#119](https://github.com/NakamaDevs/koba/issues/119), #120, #125, #128, #132, #139, #140 and #142.
Target release `v0.32.0`.

## Goal

The owner can leave during development and return to one list of outcomes.
Show which work advanced, which work stopped, what needs a decision and what reached its destination.

## Decisions

- Keep the selected ticket open when a check changes the list. Separate the active filter from the selected ticket.
  Preserve the current evidence selection. A repository limit always wins.
- Open the ticket with the latest useful result, the next action and its owner.
  Show the actual question type. A user stop is a stop. A queued ticket cannot start again from the page.
- Start with a saved scope, source and checks. Distinguish parallel work, waiting prerequisites, a failed check and a reused result.
  Keep the detailed graph, run history, raw steps and cost drill-down available on demand.
- Separate a reported delivery, a verified local candidate and acceptance at each destination.
  Show failed attempts next to their correction. A missing receipt, lost connection or unknown result cannot indicate success.
- Read the cached duration and queue sample. Never call a tracker or run a shell command to render a page.
- Give the owner a path to continue an eligible thread with the last evidence. Preserve the selected ticket after an action.
  Do not start a completed operation again. Only the existing program can publish or promote a change.

## Limits

Use a synthetic workspace first. Keep a preview distinct from a real action. Use normal Koba permissions.
A recorded check proves only its input. Testing a simulated destination does not prove a release.

## Criteria

```gherkin
Scenario: K82-AC1 A check changes the filtered list
  Given a selected ticket in Stuck
  When its check succeeds or the owner changes the filter
  Then the ticket and its chosen evidence stay open in the same repository
  And Back restores the current list

Scenario: K82-AC2 An ordinary wait is not a second task or a decision
  Given a queued ticket, a stopped run and a recorded product decision
  Then the page offers no second start for the queue
  And only the product decision needs a business answer

Scenario: K82-AC3 See what ran and what shipped
  Given two independent checks, a restart and an unconfirmed release
  Then the page shows the last result, pending work and the cause of a wait
  And the owner can inspect retries, receipts and the applicable evidence

Scenario: K82-AC4 Inspect the cost of a wait
  Given a sample of timed attempts
  Then the owner can see the number of samples, elapsed time and known queue delays
  And a missing or stale sample stays distinct from a zero duration
Scenario: K82-AC5 A project status and local results have different sources
  Given an issue in progress with local check results and no recorded agent run
  Then Work shows the project status without claiming that an agent is active
  And the evidence panel shows the checks without an empty result warning
Scenario: K82-AC6 An agent reads the same work as the owner
  Given a priority filter, a ticket with branches and two release receipts
  When an agent reads Work and the ticket through the page tool
  Then the items, checks and delivery states match the visible results
  And the answer does not contain the program output, credentials or a prompt
Scenario: K82-AC7 Return to the last result from a phone
  Given a result for a ticket now closed and an old draft in a different repository
  Then the result remains available from Work, including the ticket and its evidence
  And the selected repository excludes unrelated drafts and results
  And the first visible item is available without opening a filter

Scenario: K82-AC8 Find a slow step without searching logs
  Given one repair recorded by the workspace collector
  Then Work links the measured change to its original attempt
  And a filter for another repository hides the repair
```

Scenario: K82-AC9 Open a recording from an outcome
  Given a completed attempt has a pinned local recording
  When I open Work or the ticket
  Then I can play the recording without searching attempts
  And the player identifies the attempt that supplied it
  And the preview cannot dispatch an agent

Scenario: K82-AC10 A check recovered on its second try
  Given the verification command recorded a temporary failure and a successful retry
  When I inspect the proof
  Then I can see both results in order and the final command result
  And no raw log enters the proof

Scenario: K82-AC11 Reach every filter on a phone
  Given Work is open at a width of 320 pixels
  When I search or select a repository
  Then Focus, Stuck and All remain visible without a horizontal scroll
  And I can select other filters, read the selected repository and clear the filters

Scenario: K82-AC12 Follow a problem to its repair
  Given a failed check and a measured slowdown on the same ticket
  When I open its result
  Then the list and ticket agree on the failed check
  And the timing links to the exact attempt and its local repair if present
