# K59. Recover a capacity check

Issue [#133](https://github.com/NakamaDevs/koba/issues/133). Part of [#119](https://github.com/NakamaDevs/koba/issues/119).
This extends [K46](k46-stay-up-on-a-busy-computer.md) and [K54](k54-queue-of-tickets.md).

## Problem

Only the task that checks queue capacity can clear the busy flag.
If the task fails or stops responding, the queue ignores every later request.
An update during a successful check can also be lost.
This can delay work before the start of a step. It does not explain every stalled Jido turn in #115.

## Decision

Monitor the check. Limit its time. Keep one pending refresh while it runs.
After a crash or timeout, record a short cause and retry once after a delay.
Leave a second failure for the next regular check. Do not send a question to the owner.
Use the monitor reference to reject a late reply or timer.
Only the capacity task can time out here. Never stop the agent, the ticket or its Rex session.
Read the current run before dispatch. The normal transaction checks the place again.

## Criteria

```gherkin
Scenario: K59-AC1 A change occurs during the check
  When several requests arrive before the first result
  Then one new check follows the first and no checks overlap

Scenario: K59-AC2 A worker fails
  When the check exits without an answer
  Then Koba records the problem and starts one delayed retry
  And a second failure cannot start an unbounded loop
  And the next request can start another check

Scenario: K59-AC3 A check stops responding
  When the check exceeds its time limit
  Then only its worker stops and a fresh check can run
  And a late timer or result cannot clear the new check or start a ticket

Scenario: K59-AC4 A result returns
  Then only distinct, unfinished, queued runs without another runner can start
  And the existing heavy step and durable queue tests still pass
```

## Proof

Use controlled workers, explicit messages and process monitors. Use a dedicated test database.
Test both the worker and the normal queue path.
