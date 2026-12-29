# K78. Check a computer before recovery

Issue [#144](https://github.com/NakamaDevs/koba/issues/144). Target release `v0.32.0`.

## Goal and limits

Show the cause and the next check for each computer, also when it has no clones.
`Koba.Computers.Recovery.summary/3` reads a computer and the connected IDs.
`summary/4` also accepts independent observations. The page can use the summary without a write.

Use the inventory limit of 600 seconds. Each extra observation must identify the same computer
and be less than 60 seconds old. A route check and two independent service checks must agree
before recovery. A separate check must confirm that no run is active. Check these conditions
again before a retry. Missing evidence stops recovery.

Only `Recovery.simulate/6` can try a fixed service or runner restart in a local example.
The policy must permit that target. A confirmed power loss needs its own policy and manual
review. No example operates a device, uses a network or changes a run.

`Recovery.record/7` does the same example once for a key, and saves its start and its report. It uses the local journal
of Koba in the database, so there is no migration. `Recovery.history/1` reads the records of one computer. The limit is
100 records for each computer, and Koba deletes none. A record without an end is unresolved: the computer gets no other
attempt, and no command ends it yet. A server saves no record.

## Criteria

```gherkin
Scenario: K78-AC1 The inventory is missing or old
  When a computer has no current report
  Then the summary asks for a check and does not infer a power loss or a service failure

Scenario: K78-AC2 Independent checks
  When the route is unreachable or the checks disagree
  Then the summary identifies the problem and no restart occurs
  And only two matching power checks can confirm that the computer is off

Scenario: K78-AC3 Protect runs and power
  Given a missing run check, an active run or a policy that denies the target
  Then no attempt occurs
  And a power policy can only permit manual review

Scenario: K78-AC6 A synthetic restart
  When the permitted service or runner accepts a restart
  Then only a successful probe confirms recovery
  And the result records the target, attempts and probe

Scenario: K78-AC7 A failed attempt
  When the first attempt fails before the restart
  Then the example waits five seconds on its simulated clock
  And it tries at most once more with valid evidence

Scenario: K78-AC9 The record of an attempt
  When an example ends, also with a refusal
  Then its time, target, attempts, probe and result are there after a restart
  And a repeat with the same key gives the first record and makes no attempt

Scenario: K78-AC10 A stop during an attempt
  Given a saved start without an end
  Then Koba shows it as unresolved and makes no other attempt

Scenario: K78-AC8 The local example
  When a person runs mix koba.recovery --demo
  Then the task shows the synthetic result and refuses other arguments
```

Run `mise exec -- mix test test/koba/computers/recovery_test.exs test/koba/computers/recovery_record_test.exs`.
The connector tests cover K78-AC4 and K78-AC5.
