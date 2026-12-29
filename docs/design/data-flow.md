# From observation to verified result

[Journey](journeys.md) · [Terms](../../CONTEXT.md) · [Examples](examples.md)

This is a proposed design. The existing server can read inventory. It cannot yet dispatch this distributed workflow.
Koba must work with no connected browser. A read may move a personal reading position. It cannot authorize or trigger delivery.

```mermaid
flowchart LR
  Sources["Tracker · Git · checks · timers"] --> Inbox["Scoped observations"]
  Inbox --> J["Koba · Jido"]
  J <-->|"Turns and reservations"| DB[("PostgreSQL")]
  J -->|"Leased work"| N["Node agent"]
  N --> R["Rex server · session"]
  R --> A["Tab A · pane · guest A"]
  R --> B["Tab B · pane · guest B"]
  A --> P["Checks and evidence"]
  B --> P
  P --> Inbox
  J -->|"Verified inputs"| E["Delivery program"]
  E --> T["Destination"]
  T -->|"Receipt and behavior probe"| Inbox
  DB --> V["Work · target and proof"]
  DB -->|"Derived samples"| D[("DuckDB")]
  D -->|"Regression signal"| Inbox
```

## The facts that each view needs

| Claim | Authority and key | Incomplete evidence |
| --- | --- | --- |
| Due in this cycle | Tracker scope, issue ID, exact cycle, priority, due date and local zone | Keep unknown dates separate. A closed issue cannot certify delivery. |
| Running | Current node lease, operation, attempt, process identity and fresh progress | A watcher poll, available server or matching pane title proves no progress. |
| Recovered | Original failure, diagnosed cause, corrected input and successful recheck | An agent exit or a new attempt alone cannot resolve a failure. |
| Usable here | Required criterion, revision, artifact digest, destination, observed version and behavior check | Keep the last observed version and time. A receipt alone means submitted. |
| Changed since I looked | Workspace, reader, committed event cursor and unique change identity | A late event enters the next read. A background refresh never consumes it. |
| Slower than usual | Matching task, input class, machine class, toolchain, sample size and window | Record missing durations as unknown. One outlier cannot trigger endless repairs. |

### Identity before scheduling

Use stable workspace, project and repository IDs. Map each tracker item by source, account and immutable item ID.
Resolve a repository copy by node, root and checkout ID. A path, name or issue number is display data.
Store the requested outcome, versioned criteria, exclusions, required destinations and policy version.
Keep explicit links when several tickets support one outcome or one ticket affects several products.

Each observation carries a source ID, event ID, source order if available, occurrence time, receipt time and scope.
Record a new local sequence at commit. Deduplicate within the source and workspace.
A changed duplicate is a conflict. Preserve both observations for diagnosis.
Use source order for current destination state. Use the local sequence for unread changes.
If ordering is ambiguous, probe the destination again. A late receipt cannot undo a newer rollback.

## Why independent work can continue

Jido handles each incoming signal against saved state. A workflow node declares its prerequisites, input identities, validation and effect.
The planner can add a regression check, a repair or an alternate candidate. Reject cycles and missing references before dispatch.
Recompute the ready set when a result, permission, resource, lease or timer changes.
A hold has a cause, scope, next observation and retry policy. It only affects dependent nodes.
The UI can order events in time without forcing execution into that order.

```mermaid
flowchart TD
  Goal["Restore the import"] --> A["Candidate A · microVM"]
  Goal --> B["Candidate B · microVM"]
  Goal --> Guide["Independent guide check"]
  A --> Reject["299 rows · reject"]
  B --> Phone["Phone · edit lost"]
  B --> Desktop["Desktop check"]
  Phone --> Case["Reproduce · failing test"]
  Case --> Fix["Repair checkpoint"]
  Fix --> Verify["Verify final revision"]
  Desktop --> Verify
  Verify --> Policy["Release evidence complete"]
  Guide --> Policy
  Policy --> Package["Clean install"]
  Policy --> Server["Observe live behavior"]
  Policy --> Store["Store review · recheck"]
```

The desktop result is history when its revision changes. Verify the final revision against every affected criterion.
Keep a result only if its required inputs, toolchain, environment, policy and dependency evidence still match.
A failed alternative cannot veto a valid independent solution. Compare correctness before cost.

### Where execution lives

- One active coordinator owns scheduling for a workspace. A durable Jido turn records the next intent with its outbox entry.
  Keep the workflow, attempt history, leases, operation keys and receipt references in PostgreSQL.
  Use Jido Session and Thread for linked history. Keep prior session imports as historical sources.
- A node connects outbound on the private tailnet. Check identity, workspace, repository, allowed operation and current policy.
  An inventory-only node cannot accept work. Keep credentials and local paths on the node.
- Select a healthy executor using capabilities, platform, memory, disk, CPU pressure, budget and measured demand.
  Reserve capacity before starting. A depleted account holds its own work. Reassess on reset or a valid fallback.
  Codex, Claude Code, Cursor and Antigravity require explicit capability evidence. A manual editor cannot fill an unattended slot.
  Compare Pi Durable against direct adapters with the same interruption, accuracy, cost and recovery tests.
- Persist the node, Rex server identity, session ID, tab ID, pane ID, guest ID, lease epoch and attempt ID.
  Rex manages terminal sessions. A node adapter provisions and verifies the microVM.
  A pane runs a scoped guest command. Parallel tabs can coordinate separate guests and providers.
  Distinguish command exit, agent completion, check result and accepted outcome.
- Collect progress, exit status, change set, recorded inputs, demo, screenshots, logs and test evidence for each attempt.
  Keep artifact metadata with the attempt. Write private bytes to durable storage and verify their digests.
  Reclaim only disposable resources without live dependencies or unique changes. Preserve the original working copy.

### Detect, repair and continue

After a crash or a missed pulse, compare the last progress event with the lease and the original node.
A live worker can reattach. A completed worker can return its receipt. A silent worker is unknown.
Fence an obsolete lease before moving work. Resume a safe check from the last valid checkpoint.
Keep an unconfirmed effect reserved across revisions. Do not replay it on a timeout.

For a repeatable defect, record the failing input and add a regression test first. Fix the cause and check it.
A repair must change the evidence or strategy. Bound retries by cause, time, spend and observed progress.
Try a permitted alternate worker or strategy. Obtain an independent assessment when the approach stalls.
Create one linked investigation for a recurring regression. Store its diagnosis, verification and prevention rule.
A known external wait schedules a new observation. A failed strategy alone never creates a human decision.
Only an indispensable choice after viable alternatives are exhausted can interrupt the owner.
Bind the exceptional answer to its subject, actor, policy and requirement version. Recheck authority on use.

### Delivery and reconciliation

Reserve the logical effect before invoking the repository delivery program. Identify the operation across retries.
Serialize conflicting writes on the same target even if a new revision arrives. Recheck current evidence before executing.
A receipt proves the destination recorded something. The current revision and a behavior probe establish usable service.
Where a service lacks idempotency, reconcile first. Keep the write isolated if its result remains unknown.
Do not claim exactly-once delivery from a local transaction alone.

During a tracker outage, continue eligible local checks. Store one outbox item per intended update.
On reconnect, inspect remote state and version before writing. Apply only the missing effect.
Keep solo and collaborative repository rules distinct. A required reviewer or store review is an external dependency.
Check again when that dependency changes. A draft, build, submission or published file cannot establish customer acceptance.

### What the reader sees

Group by outcome and show verified changes first. Display the current cycle risk even if the digest is empty.
A quiet source needs a recent successful read. Show uncertainty and the last good result when that read is stale.
Only advance a reader's cursor through the displayed snapshot. Keep the cursor isolated per workspace and reader.
An optional priority change creates a new versioned intent. A page load, replay or chart has no such effect.
Guard every page, event stream, deep link and artifact with the same workspace checks.

### Metrics stay separate

Use a single local writer per DuckDB file. Partition disposable experiment files by worktree or guest.
Export immutable samples before cleanup. Deduplicate the central import by workspace and source event ID.
Record time queued, time running, time held, repair duration, resource use, false completions and interruptions per verified outcome.
Use separate timings for overlapping checks and elapsed delivery. Never sum concurrent durations as elapsed time.
An unavailable report must leave dispatch, evidence and recovery intact. See [DuckDB concurrency](https://duckdb.org/docs/stable/connect/concurrency).
