# K68. Measure the delivery cycle with DuckDB

Issues [#148](https://github.com/NakamaDevs/koba/issues/148) and [#145](https://github.com/NakamaDevs/koba/issues/145). Target release `v0.32.0`.

## Goal

Find slow steps, repeated attempts and failures. Retain measurements independently of the operational database.
Make the effect of a change measurable without adding another dependency to the dispatch path.

## Decisions

- Keep operational run, lock and attempt records in PostgreSQL. Use DuckDB for the analytical facts and aggregates.
  Compare the two with synthetic data and isolated processes. Include the start, disk use, write contention and recovery.
- Run a single local writer for one configured file. Cap memory, rows and execution time. Use an explicit executable.
  Keep network extensions, shell startup files, untrusted SQL, secrets and terminal contents out of this path.
  Keep a missing or busy database visible without blocking a worker or a LiveView.
- Record source, run, attempt, step, state, timing, result and retry information when available.
  Unknown times stay unknown. Distinguish queue time from elapsed execution. Do not add an analytical table to PostgreSQL.
  Give each fact a stable identity. Replaying a batch updates that fact. Do not count it twice.
- Separate each workspace. Each temporary environment can use a private file. Export a bounded set of typed records.
  Replay it into the destination and confirm the import before cleanup. Never execute SQL from an imported file.
- Show sample counts, date range, failures, retries and duration percentiles. Read cached summaries in Work.
  Do not label a single slow test as a regression. Koba records the source of the time measurement.
- Compare five completed first attempts with the previous five for steps 7, 9, 13 and 14.
  Keep the workspace, repository, step, attempt kind and execution place separate.
  Skip old attempts, known cold starts, missing times and imports.
  Read attempts again when the run changes. A superseded result cannot become a new repair.
  The initial rule requires twice the median and an increase of at least five seconds.
  A local repair records the last ticket, attempt, revision when known and the observed times.
  This item grants no permission to start work.
- For each open repair in the valid local configuration, create one draft in the Planner.
  Save only the repair ID and the draft link in PostgreSQL. Keep the measurements in DuckDB.
  The message of the plan names the source ticket, step, attempt and commit. It has no measurements.
  Before the claim, check the source attempt in PostgreSQL. A superseded source creates no draft.
  A later comparison that still confirms the regression replaces a superseded source and its measurements.
  Use one transaction for the claim, plan and draft. On replay, read the existing link.
  Do not change a draft after the owner edits it. If the owner deletes it, keep the claim.
  A resolved or repeated repair cannot create a new draft. Do not publish a ticket or start a model.

## Limits

A local analytical store cannot decide if a change can ship. A receipt and matching checks still determine acceptance.
A file copy requires a clean checkpoint and a closed writer. The journal belongs to the database until recovery completes.

## Criteria

```gherkin
Scenario: K68-AC1 Repeat or extend a measurement
  Then one attempt has one row after a retry of the write
  And another attempt has a separate row
  And missing times stay unknown

Scenario: K68-AC2 Inspect the evidence
  Then counts and percentiles come from the saved facts
  And a restart and a second read preserve the result
  And the page distinguishes a stale sample, a missing engine and an empty file

Scenario: K68-AC3 Import one isolated result
  Then the import checks the record types and destination
  And replay does not count the same attempt twice
  And unrelated workspaces stay separate

Scenario: K68-AC4 An unavailable store
  Then an absent executable, a locked file and a long query cannot stop dispatch
  And no prompt or connection data reaches the store
  And a damaged file is not reported as a busy file, and Koba does not change it

Scenario: K68-AC5 A slow test stage
  When the recent median meets both limits
  Then the backlog has one local repair for this stage and source
  And replay and restart keep its identity
  And one slow attempt cannot create a repair
  And one draft links to the repair across concurrent reads and restarts
  And a removed draft stays removed
  And a repair with a superseded source and no draft creates none until a new comparison confirms it

Scenario: K68-AC6 A healthy control
  When five new results return to within 25 percent of the baseline
  Then only the matching repair closes
  And the original comparison stays available
  And a new regression of the same stage marks the same repair as repeated
```

## The rate, the window, the tokens, the revision and the health (#190, #145)

- A summary gives the failure rate: the failed attempts divided by the ended attempts. An open attempt has no result.
- Each metric has its observation window: the first and the last attempt that gave it a sample.
- The tokens of a fact are the tokens in and the tokens out of its attempt. An attempt without a number has no value.
- The revision of a program is the commit that it saw. The revision of a review is the commit that it read. An
  agent writes no commit, so its revision is the commit that the last program before it saw in the same run.
- Koba reads each health page that a project names in `koba.json`, at most one time in 5 minutes. The reads are in
  the table `health` of the same file, apart from the delivery facts. A row has a hash of the address, the time,
  the result, the status and the milliseconds. A read older than 30 days goes.
- Overview shows "Not known" for a project without a read, for a workspace without a health page, and for the
  user-visible checks. Koba has no read of a user-visible check.
