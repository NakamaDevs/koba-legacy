# K72. Compare solutions in separate sandboxes

Issue [#131](https://github.com/NakamaDevs/koba/issues/131). Target release `v0.32.0`.

## Goal

Compare candidate patches on the same fixture. Keep the evidence and protect work that has no verified copy.

## Decisions and limits

- Use one ticket, revision, fixture, image digest, seed and test plan. Include a control.
  For an engine trial hold the patch fixed. For a solution trial hold the engine fixed.
  Keep each trial's identity, disk, database, ports and Rex session separate.
  Record the host class, architecture, guest limits and cache state.
- Use at least two rounds. Reverse the order on alternate rounds. Set time and resource limits first.
  Record individual failures. Keep each result by its trial ID. Resume only missing trials.
- Compare correctness first. Show the check and its revision, patch and artifacts.
  Record setup, warm time, idle memory, CPU, disk, sleep, wake, tokens and cost separately.
  Report medians and ranges. An unknown value stays unknown. Never select a winner automatically.
  With different conditions, report a mismatch. Preserve every result.
- The provider boundary accepts a prepared trial. The local provider uses a synthetic fixture in memory.
  It records local elapsed time, process memory and reductions. These are not guest measurements.
  The CLI shows a stacked report. The Work screen can use the same rows side by side on desktop.
  The current local provider compares the first and second execution after setup. It records two memory readings.
  These are observations, not a process peak. The local limit is a check of these observations.
  A report contains only synthetic metadata. It is safe to save and load this report to resume.
- Keep a sandbox with an active job, an unpublished change, an unverified upload or an unknown owner.
  Retain the selected patch and report. A cleanup plan can recommend collection only after proof of transfer.
  Report recovered bytes only from a confirmed measurement. No command in this change deletes files.
- No virtual machine, real host, remote job, credential or transfer is part of this demonstration.
  The provider needs separate acceptance on local and remote Linux hosts before real use.

## Criteria

```gherkin
Scenario: K72-AC1 Matched trials
  Then the control and each candidate have independent resources
  And each round reverses the order of the previous one
  And a mismatched host or fixture has no comparison

Scenario: K72-AC2 Results
  Then failed checks and exceeded limits stay visible
  And a restart reuses completed trials without another run
  And the report gives separate values for setup, warm runs and unknown measurements

Scenario: K72-AC3 Retention
  Then an unpublished change or an unverified upload prevents collection
  And a confirmed archive preserves the patch and report
  And only a measured removal can give a recovered size
```

## Plan

1. Test the plan, results, limits and resume in `Koba.SandboxTest`.
2. Add a provider contract, a synthetic provider and a report. Test the retention rules.
3. Run `mix koba.sandbox --demo` and save the results under `evidence/gh131/`.

## Increment: durable synthetic guest trials

Jido records one claim before each QEMU trial. The claim binds the workspace,
experiment, trial, inputs and executable digests. A matching saved result is
read again. A claim without a result remains unknown and cannot start twice.
A changed claim is rejected. A guest's numeric result is a report, not a
verified release. A wrong number is a failed check. Keep both results after
their temporary disks are removed. Never select a winner automatically.

### Command result

The command must return a failure status when the guest reports the wrong value.
Preserve the recorded value and cleanup result for inspection.
