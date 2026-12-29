# K66. Continue ticket work

Issues [#125](https://github.com/NakamaDevs/koba/issues/125) and
[#127](https://github.com/NakamaDevs/koba/issues/127). Target release `v0.32.0`.

## Goal

Continue from recorded work and show the next useful action after an interruption.

## Decisions and limits

- Use the saved run and ordered attempts as the checkpoint. Keep replaced attempts in history.
- Use the newest valid attempt for the current result. Keep reported evidence distinct from checks.
- Give the agent the previous result and the next step. Do not infer permission from a handoff.
- Do not answer trust or permission questions. Keep manual controls and delivery gates.
- Do not start another Rex session when its status is unknown. A missing tab is not an outage.
- A read of continuity does not start work, run commands, or change a ticket.

## Criteria

```gherkin
Scenario: K66-AC1 Read the checkpoint
  Given ordered attempts with a replaced attempt
  When a person reads continuity
  Then the result uses the newest valid attempt
  And it shows its state, handoff, revision and evidence
  And it keeps the recorded thread in execution order

Scenario: K66-AC2 Continue safely
  Given an open attempt and an unknown Rex response
  When Koba recovers
  Then Koba does not start another session
  And the owner can see that the session status is unknown

Scenario: K66-AC3 Missing tab
  Given a saved session and a confirmed missing tab
  When Koba recovers
  Then it waits for the owner to inspect the session
  And it keeps the manual permission and delivery rules
```

```gherkin
Scenario: K66-AC4 An uncertain creation result
  Given Rex may have received a request to create a session or tab
  When its response is missing or invalid
  Then Koba keeps the attempt open and asks the owner to inspect Rex
  And Koba does not start another session
  But a program that Koba cannot start is a definite failure
```

```gherkin
Scenario: K66-AC5 A name does not prove an identity
  Given a lost launch reply
  And two tabs with the name of the attempt, or two panes in its tab
  When Koba recovers
  Then it keeps the attempt open and shows the candidates
  And it does not attach, send a key or close a pane
  But one tab with the ID of the attempt and one pane is the original worker

Scenario: K66-AC6 A program with an unknown result
  Given a saved launch of a program without a result
  When Koba restarts and the instructions name another program
  Then Koba keeps the first launch and asks the owner
  And it starts no program, in each engine

Scenario: K66-AC7 An answer and a restart
  Given an answer in the database and no next step
  When Koba restarts
  Then the next step starts one time

Scenario: K66-AC8 A lost launch has a time limit
  Given an open attempt without a pane
  When Rex gives no known location for 5 minutes
  Then the run needs a decision and shows the reason
  And Koba continues to look for the original tab in a saved session
  And one known worker goes on without a second start

Scenario: K66-AC9 A terminal answer has one question
  Given a page that shows a question in a pane
  When the pane, the attempt or the text changed
  Then Koba refuses the answer, sends no key and reads the terminal again
  And a second click on the same question sends nothing
```

Limit: when Rex loses the reply for the first session, Koba has no session ID. It holds the attempt.
It does not search the other sessions.
