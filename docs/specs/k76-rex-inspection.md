# K76. Inspect a Rex location

Issue [#146](https://github.com/NakamaDevs/koba/issues/146). Target release `v0.32.0`.

## Goal and limits

Resolve saved session, tab and pane identities for a ticket on an allowed node. Give a bounded,
typed observation. Do not expose a terminal, send keys, capture output or launch a program.
A fixture can demonstrate this without a real Rex session.

## Criteria

```gherkin
Scenario: K76-AC1 A saved location
  Given a scoped ticket and saved session, window and block IDs
  When an observer supplies the current tab identities
  Then the result says whether the saved tab is present, missing or unknown
  And it keeps the node and workspace with the observation

Scenario: K76-AC2 Wrong scope
  Then an unapproved node or another workspace is refused
  And no terminal output, input or credentials enter the result

Scenario: K76-AC6 The location on the page of a ticket
  Given a ticket with a run
  When a person opens its page
  Then one closed disclosure has the computer, Rex server, session, block, step attempt,
    time of the last observation, and state
  And the state is confirmed for 2 minutes after Rex said that the pane of the open attempt works
  And it is stale after that time, when Rex does not answer, when the run ended, or when the
    authority of the run changed
  And it is unknown without an observation
  And a missing record says "Unknown"

Scenario: K76-AC7 A foreign saved location
  Then an ID from another workspace, repository, computer, run or attempt does not show
  And the page says that the saved location does not match the ticket
```

The page reads only the records of Koba. It makes no Rex call for this disclosure. It reads the age
again each 30 seconds. One conversation for all steps has no attempt, so its observation is unknown.

[K66-AC5](k66-agent-continuity.md) has the rule for a tab that Koba finds only by its name.
