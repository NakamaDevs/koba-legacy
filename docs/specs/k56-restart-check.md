# K56. Check the work at risk before an update

Issue [#124](https://github.com/NakamaDevs/koba/issues/124). Target release `v0.32.0`. This extends [K51](k51-fast-restart.md).

## Goal and limits

The owner can check the current release before a build.
Use the running version and its own `Koba.Release.look`. Start no keeper, build, backup, migration or database.
Show the work at risk and count ongoing Rex and durable headless runs when the version supplies the counts.
An older version can omit a count. Show that it is unknown.
Refuse to declare a stopped, changing, incompatible or unresponsive release ready.
The check gives a snapshot. It cannot reserve a quiet interval or predict the migrations of a future build.
Keep the normal update confirmation. An opt-in safe update must refuse to interrupt known work.

## Criteria

```gherkin
Scenario: K56-AC1 The owner checks a running release
  Given the release reports Rex and durable headless runs
  When the owner runs mise run local:check
  Then the command gives the version and available counts
  And it changes no running program, version or data

Scenario: K56-AC2 A restart can interrupt work
  Given a headless step, conversation, review, plan or draft that a restart can interrupt
  Then the check explains the risk and exits with a failure
  And an update with --safe stops before it interrupts work
  And --yes cannot override --safe

Scenario: K56-AC3 The result is uncertain
  Given Koba cannot verify the current version or its database
  Then the check exits with a failure
  And it does not start Koba
```

## Proof

Test `scripts/local.pl` with the synthetic keeper in `test/koba/local_test.exs`.
Check `Koba.Release.changes/0` against PostgreSQL in `test/koba/release_test.exs`.
Keep restart and rollback tests. Never run a real update to test a check.
