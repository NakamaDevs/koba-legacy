# K69. Proof for each delivery destination

Issue [#142](https://github.com/NakamaDevs/koba/issues/142). Part of [#119](https://github.com/NakamaDevs/koba/issues/119).
Target release `v0.32.0`.

## Goal

Show what the owner can use for each repository and revision. A release with one available package can still
have a server without proof or a store that waits for review.

## Decisions

- A policy names the repository, ticket, source revision, version, checks and destinations.
  Each destination is required or has a reason for its exclusion. A required destination can need a signature.
- One destination has an ordered history. Each receipt names its ticket, repository, revision, destination,
  attempt, stage and evidence. A repeated receipt has one effect. Another value for the same ID is a conflict.
- Submission, review, approval, availability and acceptance are separate facts. An approval does not prove availability.
  A rejection, failure or rollback stops that attempt. Only this destination can use its next attempt.
- A required destination needs the exact source, all configured checks, a changelog, a demo, a version and a digest.
  A server needs the digest of the running artifact and a visible test. A package needs a clean installation
  of the published artifact. A signature is necessary when the policy says so.
- Read only typed receipts from the attempts of this ticket. Do not use the text of a handoff as proof.
  Keep a failed or replaced attempt in the timeline. A mismatch cannot prove the current revision.
  A receipt is a report. The result stays incomplete until a trusted source verifies the destination.
  The example shows simulated acceptance with the source `synthetic`.
- A later receipt for the same artifact can supply missing evidence. A completed report cannot accept another
  acceptance receipt for that attempt. A replaced receipt cannot change the current status.
- Keep the candidate apart from the last working version. A failed program with a valid policy, a terminal
  receipt and a new revision gives a failed candidate. It cannot return an older revision to the current view.
- For each destination, show the last working report with its version, source, receipt ID and time.
  The time is the end of the program that recorded the receipt. A rollback removes only the report of its own
  version. Without a report, the last working version is `Unknown`.
- Keep an open store review of an earlier version in view until the new version has its own store receipt.
- A newer source without a policy makes the older policy stale. The ticket then shows each destination as
  `Unknown`, with its last working report and its open store review.
- Use the success style only for the verification `verified`. No receipt can set this value. No producer of
  this value exists now, thus Koba shows a complete claim as `Reported`.
- `Targets.local_checks/1` verifies the local K65 profile for the policy revision. It checks the current tree,
  the saved inputs and the named checks. It gives only a local candidate. It cannot prove a server or a store.

## Local record

The caller gives `Koba.Delivery.Targets.preview/2` a policy and a list of receipts in their recorded order.
`Targets.for_ticket/1` takes the policy and reads the typed receipts from the selected program attempts.

```json
{
  "repository": "example/repo",
  "number": "1",
  "revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "version": "1.0.0",
  "checks": ["verify"],
  "destinations": [
    {"id": "site", "kind": "server", "required": true, "signature": false},
    {"id": "phone", "kind": "apk", "required": false, "signature": true, "reason": "No mobile app"}
  ]
}
```

Each receipt has an `id`, the same `repository`, `number`, `revision` and `version`, a `destination`,
an `attempt` from 1, a `stage`, a SHA-256 `digest` and a `proof` map.
Use `submitted`, `in_review` and `approved` for a store. A published artifact has stage `available`.
The `accepted` receipt follows that stage. A terminal receipt has stage `failed`, `rejected` or `rollback`
and a `reason` in its proof. A failure before the build can lack the digest.

- Use `checks` with an outcome for each configured name. Use `passed` or `failed`.
- Use safe references for `changelog` and `demo`. A required `signature` has a SHA-256 digest.
- A server gives `running_digest` and `visible_test` with a name and an outcome.
- An installation gives `installation` with `clean`, `digest`, `version`, `environment` and `outcome`.

The reader uses the list at `proof["delivery_receipts"]` and the checked commit at `proof["commit"]`.
A successful program has state `done` and exit status 0. A failed program can give a terminal receipt.
The candidate version is `version`. The `published_version` appears only after an `available` receipt.
`Targets.read(repository, number)` finds the last `proof["delivery_policy"]` in a successful program.
It rejects a policy for a different ticket or an older revision. A new program can give a new source.
The reader ignores incomplete programs and positive claims from replaced attempts.
The projection lists the missing evidence. `Targets.demo_inputs/2` gives the policy and receipts without a write.
The `retry` flag identifies a destination that needs a new attempt. It cannot start a program.

## Limits

This is a reader. It does not run commands, read arbitrary files, contact a store, publish, deploy or retry a program.
An accepted result applies only to the supplied evidence. It gives no permission for an action of K23.
The examples use synthetic data.

## Criteria

```gherkin
Scenario: K69-AC1 Policy
  Given two destinations for a repository
  Then Koba requires proof for each required destination
  And an excluded destination has a reason

Scenario: K69-AC2 Three destinations
  Given a live server, a store in review and a failed package
  Then Koba shows the three states at once
  And the ticket is incomplete

Scenario: K69-AC3 Separate stages
  Given a submission, an approval and a published version
  Then each fact has its own receipt
  And availability alone cannot prove acceptance

Scenario: K69-AC4 Exact evidence
  Given a different revision, package digest or version
  Then the result cannot prove acceptance
  And missing checks, changelog, demo or required signature prevent completion

Scenario: K69-AC5 Acceptance
  Given a server or a package
  Then a server needs a matching running artifact and a visible test
  And a package needs a clean installation of its published digest

Scenario: K69-AC6 A retry
  Given a rejection, a rollback or a failed package
  Then the old result stays in the history
  And only the affected destination can take a new attempt

Scenario: K69-AC7 Supported destinations
  Given a repository with a server, archive, container, package, store or workflow
  Then Koba can show each configured destination
  And it refuses unknown types and duplicate names

Scenario: K69-AC8 Ticket history
  Given saved attempts for two tickets
  Then Koba reads only the selected ticket
  And a different revision or an incomplete attempt cannot prove delivery

Scenario: K69-AC9 Evidence after a partial report
  Given an acceptance report without a demo
  When a later receipt supplies the missing demo for the same digest
  Then the report shows the evidence and the history of both receipts
  And the report alone cannot prove a production result

Scenario: K69-AC10 A local candidate
  Given the K65 profile for the current tree
  Then the reader can verify the named local checks from their saved results
  And a different source, a missing check or a changed input cannot prove this candidate

Scenario: K69-AC11 A local test destination
  Given two test destinations and one lost reply
  When the worker reconciles the saved operation
  Then the target view shows each receipt once for its exact digest
  And a missing or changed receipt cannot prove the result
  And the local result stays synthetic

Scenario: K69-AC12 A candidate and the last working version
  Given a working report for one version and a failed or rolled back candidate
  Then each destination shows the candidate and the last working version separately
  And the working version has its source, receipt and time
  And a store review of the earlier version stays in view
  And a report never has the success style
```

## Proof

Run `mix test test/koba/delivery test/koba_web/components/delivery_targets_component_test.exs
test/koba_web/live/delivery_candidate_live_test.exs`. See [the evidence](../../evidence/gh142/NOTES.md).
