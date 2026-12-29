# K75. Compare interrupted model work

Issue #134.

## Goal

Compare direct restart and checkpoint resume on the same synthetic work.
Jido keeps the trial claim and result. This is not a model benchmark.

## Decisions and limits

- Each trial fixes its revision, work size, interruption and call budget for both paths.
- Each synthetic call costs one unit. Show interrupted and replay calls separately.
- A stop and a quota refusal have known outcomes. A hang has an uncertain outcome.
- The synthetic quota refusal costs no call. The comparison assumes quota returns before replay.
- Direct restart repeats model work. Checkpoint resume starts after known completed work.
- A receipt identifies each completed operation. Repeated work does not create another receipt.
- An uncertain operation stops both paths. Neither path replays it.
- An unfinished Jido claim is unknown. Do not run it again. Reject changed inputs.
- Pi Durable is unsupported by the real adapter. This trial does not run Pi Durable.
- The checkpoint is simulated. Jido stores the trial claim and result, not a model checkpoint.
- The trial does not run a model, access a network, or measure money or elapsed time.

## Criteria

```gherkin
Scenario: K75-AC1 Compare matched work
  Given the same revision, work and budget
  When the model stops halfway or has no quota
  Then the report separates interrupted calls from replay calls
  And each operation has at most one receipt

Scenario: K75-AC2 Hold uncertain work
  When a model call hangs with an uncertain outcome
  Then neither path replays it
  And the report keeps the uncertain cost and incomplete result

Scenario: K75-AC3 Keep the trial
  When Jido records a claim and result
  Then the same trial reads the result after restart
  And changed inputs or an unfinished claim cannot start again

Scenario: K75-AC4 Real adapter
  When Pi Durable is requested
  Then the adapter returns unsupported and does not claim a run
```

## Plan

1. Test `Koba.Work.ProfileTrial` with Jido in `Koba.ProfileTrialTest`.
2. Add the synthetic comparison and a local `mix koba.profile_trial --demo` command.
3. Run the focused test. The integrator owns full verification and evidence.
