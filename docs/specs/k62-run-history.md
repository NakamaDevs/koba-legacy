# K62. Follow a run through Jido

Issue [#137](https://github.com/NakamaDevs/koba/issues/137). Target release `v0.32.0`.
See [K48](k48-durable-steps.md) and [K23](k23-steps-to-the-end.md).

## Goal

Review one run, in execution order, including a correction or return to an earlier step.
Keep a link to each attempt. Read the history without a transcript, a model call or a new process on a worker.

## Decisions

- Use the existing PostgreSQL attempts as the source. Build a Jido Session and its Thread for one run on demand.
  Its stable session ID identifies the run. Its entries identify recorded attempts in order.
  Rebuild it after restart. Do not add a second journal that can disagree with Koba.
- Use the saved turn only on durable runs. Keep superseded work visible.
  A recorded session proves history. It does not give a provider resume token.
- Keep the existing permission checks and the older Entire pages. Never include a raw event, prompt,
  handoff, local folder, provider key or transcript in the new thread.
- Link directly to a run and an attempt from the ticket. Select earlier and later entries by their identity.
  Keep the read interface bounded and usable on a phone.

## Criteria

```gherkin
Scenario: K62-AC1 A repeated step
  Then a failed attempt, its correction and its next check have distinct entries
  And their identifiers and order survive a fresh read
  And a closed run produces a closed Jido session

Scenario: K62-AC2 Read one attempt
  Then the owner can move in both directions and reopen the exact attempt
  And an attempt of another ticket cannot appear
  And the API shows the same history with bounded output

Scenario: K62-AC3 Compatibility
  Then a run without a durable turn shows no invented turn
  And older Entire history stays available with its own access checks
  And private handoffs and program output do not appear in the thread
```

## Proof

Use Jido session encoding, stored attempts, ticket navigation and the read API.
Verify mobile and desktop behavior on an isolated synthetic workspace.
