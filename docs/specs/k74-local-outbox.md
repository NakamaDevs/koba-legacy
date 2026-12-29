# K74. Keep an operation during an outage

Issue [#141](https://github.com/NakamaDevs/koba/issues/141). Part of [#119](https://github.com/NakamaDevs/koba/issues/119).
Target release `v0.32.0`.

## Goal

Keep the local intent while Git or a tracker is unavailable. After a restart, check whether the
destination already has the result. A lost reply cannot cause a second write.

## Decisions and limits

- One durable Jido record holds the pending operations of a workspace in order.
  Each operation names its repository, ticket, checked revision, action and target.
  The key binds those fields. A changed payload digest for the same key is a conflict.
- The caller gives the current local policy for the repository. Check the revision and the permission
  again before each attempt. A protected branch needs its own permitted route.
- Save the intent and the claim before delivery. A lost reply leaves a claim with an unknown result.
  Compare the destination receipt to the key and the digest. A mismatch blocks the operation.
  A confirmed absence can permit one more attempt. An unavailable destination cannot prove absence.
- At the limit of two attempts, Koba sends nothing again, but it still looks for a late receipt.
  A receipt confirms an effect that exists, also after a changed revision or a revoked permission.
- A stop between the claim and the reply leaves the state `claimed`. Koba cannot know if another program still works,
  so it sends nothing again. Only a receipt resolves this state. There is no command that ends such a claim.
- Only the test adapter receives requests. Its own durable record stands for Git or a tracker.
  A restart of Koba must preserve both records. A preview, policy or queued item has no external effect.
  K23 alone can perform a real action. Never accept a command, a credential or a path in the operation.

## Criteria

```gherkin
Scenario: K74-AC1 Local queue
  Given a ticket with a specific revision and a permitted action
  Then Koba can keep the intent through a restart
  And a second copy of the intent has the same key

Scenario: K74-AC2 Policy
  Given a new revision, a protected branch or a revoked permission
  Then Koba holds the operation without a write to the destination

Scenario: K74-AC3 A lost reply
  Given the destination stored the operation but its reply was lost
  When Koba starts again
  Then a receipt confirms the operation
  And the destination has only one write

Scenario: K74-AC4 An unknown result
  Given an outage during delivery
  Then an unavailable destination cannot cause a retry
  And a confirmed absence permits one more attempt within the policy

Scenario: K74-AC5 Conflict
  Given a changed digest or an incompatible receipt
  Then Koba keeps the first result and reports a conflict
  And an unrelated repository can go on

Scenario: K74-AC6 Concurrent requests
  Given two requests for one operation
  Then only one claim can start the operation
  And no request from another workspace can use its receipt

Scenario: K74-AC7 An interrupted local run
  Given a saved request to run checks or reconcile local test receipts
  When the local worker starts again
  Then it checks the exact recorded plan and continues within a fixed budget
  And it skips plans that the caller only saved
  And a newer revision stops the old request
```

## Proof

Run `mix test test/koba/outbox_test.exs test/koba/outbox_replay_test.exs`. Use `mix koba.outbox --demo` and then `mix koba.outbox --resume`
in a test database to recover the synthetic operation. The example uses a fixed local workspace ID.
A later call for the same example returns the existing result. See [the evidence](../../evidence/gh141/NOTES.md).
