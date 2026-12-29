# K64. See the results of a ticket

Issue [#139](https://github.com/NakamaDevs/koba/issues/139). Target release `v0.32.0`.
This changes K1 and uses the [history of K62](k62-run-history.md).

## Goal

Understand what changed, why a check failed and what proved the correction.
Go from a priority to the recorded result without leaving the work list.

## Decisions and limits

- Keep each attempt under its step and run, with a link, source, time and result.
  Show the attempts in the order of their time, the oldest first, and open a long ticket at its newest
  attempts. Do not group the attempts of a step in another list (the owner, 2026-12-29). Allow navigation in either direction and to earlier runs.
  Keep failed, replaced, skipped and incomplete attempts distinct.
- Put the current tracker observation in its own section. It cannot prove a prior step.
  Separate an agent report, a program exit code and the result of the delivery checks.
  Show the reviewed revision separately from the commit of a merge.
- Show decisions, criteria, test names, commands, checks, missing conditions, changed files,
  commits, pull requests, releases and links to monitoring. Keep handoff details out of Jido metadata.
- Add optional typed artifacts to the step result. Support screenshots, demo recordings, links,
  documents, diagrams, reports and monitoring. Preserve the byte limit and the existing checks.
  An artifact alone gives no permission to publish. Do not follow arbitrary URLs in the backend.
  Use safe HTTPS links or repository paths. Pin files to a known revision when one exists.
  Do not guess a revision. Never serve a working tree file or a path from a request.
- Let a viewer open screenshots and play recordings in the ticket.
  Read only a regular Git blob in `evidence/` at the commit recorded for the result.
  Limit each preview to 24 MiB. Check the file type before returning bytes.
  Apply transcript access and same-origin rules. Do not load external media in the page.
- Keep the timeline useful on a phone. Use a summary, a filter and expandable detail.
  Keep earlier records readable without an artifact. Use the same records in the ticket API.

## Criteria

```gherkin
Scenario: K64-AC1 Earlier work
  Given two runs and more than one attempt of a step
  Then the timeline shows the results in order and a link to each attempt
  And a new attempt does not hide a failed or replaced attempt
  And a tracker observation cannot mark a test as passed

Scenario: K64-AC2 Evidence
  Then an exit code, the checked revision and each condition have distinct sources
  And the ticket can show files, tests, decisions and links to the results
  And screenshots, demos, documents, diagrams and monitoring retain their type
  And an unsafe reference cannot become a link or an embedded resource

Scenario: K64-AC3 A small screen
  Then a person can open the timeline and move between steps without losing the ticket
  And one can find a failed step or an artifact with a filter
  And a ticket without recorded steps says what is missing

Scenario: K64-AC4 Read access
  Then the local API can page through the results
  And a ticket cannot expose another ticket by a run or attempt link
  And the result contains no raw log, prompt or local folder

Scenario: K64-AC5 Play the proof in the ticket
  Given a recorded screenshot and video at a known commit
  Then the owner can open them and seek within the video on the ticket
  And a later edit of the files cannot change the proof
  And a different ticket, server, untrusted request or link cannot read a file
```

## Proof

Check stored runs, query limits, all link types, an unsafe reference, source attribution and a legacy result.
Use Tidewave on the isolated preview. Check mobile, desktop, keyboard and reload.
