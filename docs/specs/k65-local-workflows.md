# K65. Local workflows with dependencies

Issue [#140](https://github.com/NakamaDevs/koba/issues/140). Part of [#119](https://github.com/NakamaDevs/koba/issues/119).
See [#132](https://github.com/NakamaDevs/koba/issues/132) for the rules of publication.
Target release `v0.32.0`.

## Goal

Choose only the work a ticket needs. Record the plan, the decisions and the evidence.
Resume from the last committed decision after a stop.

## Decisions

- A ticket has one local workflow ID. Each revision gives its issue, scope, exclusions and open questions.
  The plan names the acceptance criteria and the definition of done.
  Each repository has a source tree revision and a target. A step names the criteria it proves and the steps it needs.
  The example uses a synthetic issue and tree. An open question holds its step and the steps that need it.
- A plan can start with a check. Triage is optional. The planner rejects invalid graphs before a write.
  A preview shows the order, the ready steps and the holds.
- Jido records the plan and each batch of results in a thread. PostgreSQL checks the previous revision on each write.
  A reader reconstructs the current state from the thread. A resume needs the exact plan revision.
- Independent checks can work together. A join needs all its inputs. A failure blocks only its dependents.
  A retry needs the failed attempt number. A repeated cause stops the retry.
- A new revision can refine the scope, add work or correct an input. A changed scope invalidates all results.
  Other changes invalidate the affected checks and their dependents. The old evidence stays in the history.
- Each decision gives the effective policy and the reason. A hold can apply to the workspace, repository, action or step.
  A batch has a worker limit and a time limit. The history has a size limit.
- The local Koba profile checks the working copy that built this module. It uses the checked-out commit and a fixed
  set of files. It verifies whitespace, Elixir format and the tests for the criteria of K65.
  A change to a file invalidates the checks that use it and the join. Koba checks the inputs before and after a batch.
  A later run with unchanged inputs uses the saved results.
- The input of a synthetic plan can contain only synthetic checks. No ticket or JSON plan can name a local command,
  a file, a profile or a different checkout. Only the explicit command `mix koba.workflow --check koba` starts this profile.
- A release needs checks for the exact revision. Deployment needs its own authorization.
  Acceptance needs the running artifact and a visible result. These gates remain on hold here.
  A synthetic result never gives permission for a real action.

- Koba code can give a worker module to a synthetic plan. A plan or a ticket cannot name one.
  Koba saves a claim with an operation ID before each effect. Each reply has its own commit.
  - A failed check blocks only its dependents. One retry uses a new operation.
  - A quota hold keeps the wake time. The same attempt continues after it. Three holds are the limit.
  - A lost worker leaves a claim without a result. Koba looks for the result of the operation first.
    It starts the same operation again only when the lookup confirms that no result exists.
    Two losses end the step as failed.
  - An unavailable lookup never permits a new start. After three lookups, a person must check the result.
    `Workflow.reconcile/4` looks again.
  - A new revision keeps the claims and results of the steps that did not change.
- Each step gives its status, attempt, reason and next wake time. The workflow gives the earliest wake time.
- The process `Koba.Workflow.Continuation` resumes a run with a wake time only when it has the same worker module.

## Limits

One production worker uses this contract: `Koba.Workflow.CheckWorker` runs the independent checks of step 9 of a
ticket (#140, `Koba.Workflow.Checks`). No other step of K23 uses it. A worker must apply an operation ID at most once,
also when a reply arrives late. A corrected step gets a new operation. Koba keeps the old claim only in the history.

The workflows that a person starts are a local pilot. It uses one database and one workspace. Only the local profile
starts Git for read-only checks. The pilot does not contact trackers or send messages. The checks of step 9 are the only
part of K23 that it changes.
A server can preview a plan. Only a local installation can run one.
The owner starts or resumes a workflow explicitly. A stopped batch can repeat its pure checks.

## Criteria

```gherkin
Scenario: K65-AC1 A short plan
  Given a ticket with one check and one criterion
  Then the check is ready without triage
  And preview saves nothing

Scenario: K65-AC2 Invalid dependencies
  Given a duplicate step, a missing dependency or a cycle
  Then Koba rejects the plan before any write

Scenario: K65-AC3 Independent work
  Given two independent checks and a join
  When one check fails
  Then the other check can finish
  And the join waits for a valid result from each check

Scenario: K65-AC4 Recovery
  Given a saved batch
  When Jido starts again and the same plan resumes
  Then Koba uses the saved evidence once
  And the remaining work can finish

Scenario: K65-AC5 A new revision
  Given a failed check and a successful independent check
  When the next plan corrects the failed input
  Then Koba runs the changed check and its dependents
  And the independent check keeps its result
  And a stale revision cannot replace the new plan

Scenario: K65-AC6 A bounded retry
  Given a failed attempt
  When the same retry arrives twice
  Then Koba records one retry
  And the same cause stops further retries

Scenario: K65-AC7 Policy and delivery
  Given a hold and different targets for two repositories
  Then Koba records the effective rule and keeps unrelated work moving
  And a successful local check cannot authorize release or deployment

Scenario: K65-AC8 Evidence
  Given a completed check
  Then the result identifies its revision, environment, attempt, operation, outcome and digest
  And the definition of done needs evidence for each criterion

Scenario: K65-AC9 Local limits
  Given more ready checks than the worker limit
  Then Koba works in bounded batches
  And an unsupported operation or a server cannot start work

Scenario: K65-AC10 A local profile
  Given this checkout and an explicit request for the Koba profile
  When Koba reads the commit and the approved files
  Then Git checks the diff and Koba checks format and criterion coverage
  And a second run with unchanged inputs keeps the original attempts

Scenario: K65-AC11 A change of input
  Given two checks on different files
  When one file changes or becomes unavailable
  Then Koba rejects the stale result
  And only the affected check and its dependents need a new result

Scenario: K65-AC12 A closed list of operations
  Given a synthetic plan with a local profile or a path
  Then Koba refuses it before a write or a program
  And the stored evidence has no file content or absolute path

Scenario: K65-AC13 Results of a ticket run
  Given a local step 9 with a saved program claim and individual check results
  When the runner records the result of the full command
  Then Jido keeps the named results and retries for this run, attempt and revision
  And recovery can restore a missing record without another execution
  And changed inputs or an old attempt cannot prove the current result

Scenario: K65-AC14 Faults in independent branches
  Given three branches with a failed check, a quota hold and a lost worker
  When the coordinator stops and starts again
  Then each branch continues without the others
  And a new revision runs only the corrected check and its dependents
  And the held step continues at its wake time
  And Koba finds the lost result before another start
  And each effect occurs once
```

## Proof

Run `mix test test/koba/workflow_test.exs test/koba/workflow_local_test.exs test/koba/workflow_faults_test.exs`.
Use `mix koba.workflow --demo` for a local preview. Use `mix koba.workflow --run --demo` with the test database.
Run `mix koba.workflow --check koba` twice to verify the local profile and its saved results.
The Git check covers `lib/koba/work/handoff.ex`, `lib/koba/work/server.ex`, `lib/koba/flow/turn.ex` and
`lib/koba/program.ex`. The format check covers the modules, the task and the two workflow tests.
The criteria check compares the scenario IDs of this spec with the names of the tests.
See [the results](../../evidence/gh132/NOTES.md).
