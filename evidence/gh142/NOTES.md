# K69. Delivery evidence for each destination

2026-12-29. Base `6a1560cd2e679670297111282e8a156e74a9400b` with local changes.
Elixir 1.19.5, OTP 28.4.1 and a separate PostgreSQL test database on port 54392.

- `MIX_ENV=test mix test test/koba/delivery/targets_test.exs` initially gave eight failures.
  The module was absent. The first implementation exposed a duplicate active run in the fixture.
  The test now ends the earlier run before it starts the next one.
- `MIX_ENV=test mix compile --warnings-as-errors` passed.
- `MIX_ENV=test mix test test/koba/workflow_test.exs test/koba/delivery/targets_test.exs test/koba/work_history_test.exs test/koba/delivery_test.exs`
  gave 29 tests and zero failures, seed 616698. Eleven tests cover K69.
- The example has a server with a matching digest and visible test, a store in review and a failed Homebrew package.
  The server has published version `1.0.0`. The other two have no published version. Only the package needs a retry.
  The result for the ticket is `incomplete`.
- The tests also cover a rejection, a rollback, a missing signature, an installation with a different digest,
  a failed program, an older policy, a different ticket and a repeated receipt.

## Review corrections

A second review found four defects. A partial report could not receive its missing demo.
The explicit policy reader could use an older revision. An unfinished program could prove an outcome.
A replaced rollback could change the current state.

The reader now requires a finished program with exit status 0 for a positive report.
A replaced attempt stays in the timeline. Both readers refuse older revisions.
A complete report has status `reported`. Only the synthetic example shows simulated acceptance.

`Targets.local_checks/1` matched the saved K65 checks with the current tree at
`6a1560cd2e679670297111282e8a156e74a9400b`. It returned a local candidate.
It refused another repository, a different source and an unknown check.

The combined command above with `test/koba/workflow_local_test.exs` gave 36 tests and zero failures.
The seed was 508715. Fourteen tests cover K69.

The delivery receipts were synthetic. The checks contacted no external destination.
The reader cannot publish, deploy, install a package or start a retry.
