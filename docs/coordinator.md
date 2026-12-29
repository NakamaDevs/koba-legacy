# One Koba for several workspaces

[Design issue #119](https://github.com/NakamaDevs/koba/issues/119) · [Interactive example](coordinator.html) · [Evidence](../evidence/gh119/NOTES.md)

**Proposal, 2026-12-29.** Keep Jido for decisions. Keep code and long programs on the selected computer.
A person can start on one screen and follow work on another.
The inventory and previews do not give a server permission to start work.

## What exists

This review uses [e6cde20](https://github.com/NakamaDevs/koba/tree/e6cde20114a1da00bb1181ffb394dde5c2c6829a).
The last release at review time was `v0.31.0`.
A released part can have an open issue. Check the remaining criteria before closing it.

| Area | Evidence in the code | Consequence |
| --- | --- | --- |
| Boot | [Application](../lib/koba/application.ex) separates local and server supervision. Both start Jido. | The server has readers and connections. It has no work server or queue server. Starting both schedulers could duplicate work. |
| Tracking | [Store](../lib/koba/tickets/store.ex) names a Jido agent with the repository and ticket number. [Board](../lib/koba/board.ex) adds local evidence. | Add workspace identity before combining tracker accounts. Distinguish an open ticket from a finished run. |
| Workspace | [Workspace](../lib/koba/workspace.ex) uses one saved read and one root. Its clone lookup picks the first match. | Two copies need an explicit choice. A path or repository name alone cannot identify the execution target. |
| Planning | [Planner](../lib/koba/planner.ex) keeps plans and drafts. [Setup](../lib/koba/setup.ex) and [Draft](../lib/koba/setup/draft.ex) already detect settings. | Reuse their parsers. Keep preview, approval and external creation separate. |
| Runs | [Next](../lib/koba/work/next.ex) decides the next step. [Runner](../lib/koba/work/runner.ex) starts programs and recovers attempts. | Preserve the rules. Separate assignment, execution and reconciliation from them. |
| Durability | [Engine](../lib/koba/flow/engine.ex) explicitly wakes Jido turns. [K48](specs/k48-durable-steps.md) covers runs with steps. | An unfinished part can repeat. A Jido checkpoint cannot prove the outcome of an external write. |
| Rex | [Rex](../lib/koba/work/rex.ex) can already use a local server or an alias. [Runner](../lib/koba/work/runner.ex) can search by tab label. | A name can change or repeat. Keep the actual IDs and check ownership before recovery. |
| Connectors | [K34](specs/k34-many-computers.md) admits several named roots. [Message](../lib/koba/computers/message.ex) permits only inventory requests today. | A healthy Rex server does not grant execution rights. Keep older connectors read-only. |
| Checks | [Tasks](../lib/koba/tasks.ex) schedules reviews. [Findings](../lib/koba/tasks/findings.ex) groups failures. [Heavy](../lib/koba/work/heavy.ex) limits load. | Link a finding to an attempt and revision before a correction. Apply capacity per node and cost per workspace. |
| UI and clients | [Router](../lib/koba_web/router.ex) separates transcripts. [Pages](../lib/koba/api/pages.ex) serves the CLI and MCP. | Share one read model. Keep transcript and server access checks across each client. |
| Releases | [K51](specs/k51-fast-restart.md) builds beside the running version. [Release](../lib/koba/release.ex) lists interruptions. | Reviews, plans, draft writes and some headless work need special handling. A fast restart alone cannot preserve them. |

## Decisions

1. **One coordinator.** Phoenix authenticates the owner. A workspace scopes every read and intent.
   Jido owns the decision for each ticket and the durable turns of each run.
   Keep `Next.after_last/2` pure. Keep the current Jido version during the transition.
2. **One durable record per operation.** PostgreSQL stores the assignment, version, evidence references and pending signals.
   A worker delivers each pending signal after commit. The receiver records its ID before acknowledging it.
   Keep one scheduler for a workspace. A local installation can remain independent.
3. **One outbound connection per node.** Extend the existing Phoenix channel with versioned, typed operations under #68.
   The node checks the operation against its local rules and configured roots.
   Never send shell text, repository paths from the browser, secrets or a generic command.
   Do not join the computers to an Erlang cluster.
4. **Rex runs long work.** Give each run a session, each step a stable tab and each attempt a process in a pane.
   Keep the node, server, session, window and block IDs. A display name is only a label.
   Keep the previous outcome before reusing a tab. Leave unrelated panes alone.
   Use Rex for model work, builds, tests, reviews and release programs.
   Keep short decisions, timers, scheduling and projections in Koba.
5. **The node owns its effects.** A small local journal survives a lost connection and a connector restart.
   Keep output and provider conversation IDs local. Send a bounded result, revision and evidence references to the coordinator.
   A new owner cannot take an uncertain operation just because the old owner went offline.

### Identity and ordering

| Key | What it protects |
| --- | --- |
| Workspace ID + tracker account + repository ID + ticket ID | Two accounts can use the same name and number. A rename preserves history. |
| Workspace ID + node ID + named root + relative folder | A workspace can span nodes. A node can serve several roots. Grant each binding independently. |
| Run ID + workflow revision + step ID + attempt number | A change to a workflow affects future runs only. Preserve prior attempts. |
| Operation ID + assignment generation | A repeated request returns the recorded result. A stale generation cannot complete a new attempt. |
| Node ID + event ID + sequence | Deduplicate receipts in a transaction. Detect a gap and request missing events before advancing. |
| Conversation ID + provider + worktree identity + revision | Resume only a verified conversation. Otherwise offer a new one with a handoff. |

A workspace is a policy boundary. A named root is a location.
A repository filter cannot enforce isolation. Check membership and allowed targets on every server read and write.
Keep a separate connector allowlist. A workspace can narrow its permissions.
Pin the tracker, workflow, account, costs and allowed actions at launch. Honor later revocations immediately.

### Recovery path

1. Save a selected node, operation ID and pending dispatch in one transaction.
2. The node checks the assignment, capability version, workspace, revision and local permissions.
3. The node records the intent before launch. Reconcile a crash between launch and the first saved Rex IDs.
   If ownership is uncertain, hold the operation. Never infer ownership from a matching tab title.
4. The node keeps a result until the server commits its receipt and acknowledges it.
   A duplicate receipt can get the same acknowledgment. It cannot advance the turn twice.
5. After a disconnect, show the last observation time. Keep the reservation.
   Ask the same node for the operation before retrying it.
6. On restart, resume open Jido turns and recheck due timers, decisions and queue positions.
   Reconcile outstanding operations before admitting new work. Keep an incompatible worker in inventory mode.

| Symptom | First action | What permits progress |
| --- | --- | --- |
| A test fails | Group the same failure by repository, revision, check and cause. Keep the first evidence. | A permitted fix runs the failing test again, then the required checks on the new revision. |
| A node stops answering | Preserve ownership. Show the last receipt and time. | The same node reconciles its journal, or the owner resolves an unknown outcome. |
| An agent stops talking | Check the process, output progress and a pending question. | A live pane can reopen. A saved conversation needs a verified ID. |
| A trust or permission prompt appears | Stop that step and ask the owner. | Only a valid decision for this operation can continue it. |
| A push, release or tracker write loses its reply | Read the destination and compare its revision or receipt. | Confirm the effect or get a decision. Never retry on a timeout alone. |
| A database write fails | Preserve the last committed state. Mark a stale read. | Recover the affected agent from its saved revision and reconcile before the next turn. |

Keep the existing correction limits. Add a limit for time, cost and repeated failures without progress.
A successful build, a release, a deployment and acceptance are different facts.

## Owner journeys

| Entry | What the owner does | Error and return |
| --- | --- | --- |
| Home | Open a decision, failed check or interrupted run. Follow the ticket to one attempt. | If nothing waits, show the next scheduled check. Show the last good read during an outage. |
| Repositories | Select a clone. Check the workspace, tracker, branch and workflow. Preview the exact entry. | An invalid value keeps the form. A changed inventory invalidates the preview. Leave other entries alone. |
| Computers | Filter by root and compare copies. Inspect the computer and its Rex state. | Explain an old read, an offline computer and missing Rex separately. No start control for inventory alone. |
| Ticket | Inspect the step, attempt, revision, evidence and next action. Open the exact Rex pane. | If only a transcript remains, offer a handoff. Do not claim the old conversation is live. |
| Update | Check interrupted work, reconcile results and verify the replacement. | Keep the old version when preflight fails. Refuse rollback across an incompatible schema or active operation. |

## Migration and acceptance

| Order | Deliverable | Evidence before the next change |
| --- | --- | --- |
| 1 | [#120](https://github.com/NakamaDevs/koba/issues/120), [#124](https://github.com/NakamaDevs/koba/issues/124) | Desktop and phone navigation, keyboard return, restart check and synthetic keeper. |
| 2 | [#121](https://github.com/NakamaDevs/koba/issues/121), [#123](https://github.com/NakamaDevs/koba/issues/123) | Compare two nodes and duplicate names. A preview changes no file. |
| 3 | [#122](https://github.com/NakamaDevs/koba/issues/122), #55 and #111 | Import into one default workspace. Compare counts and IDs twice. Reject cross-workspace reads, writes and signals. |
| 4 | [#127](https://github.com/NakamaDevs/koba/issues/127), #68, #100, #110 and #115 | Simulate two nodes, lost replies, a ten-minute outage and a release mid-step. No duplicated outcome or lost wait. |
| 5 | [#125](https://github.com/NakamaDevs/koba/issues/125), [#126](https://github.com/NakamaDevs/koba/issues/126), #72 and #108 | Verify exact resume or explicit handoff. Reproduce a failure, fix it once and prove the result. |
| 6 | #84, #112, #113 and #117 | Compare queue delay, recovery time, missing receipts, defects after release and acceptance evidence. |

Start with a shadow decision that launches nothing. Compare it to local execution.
Pilot one read-only check on synthetic nodes. Then test a controlled interruption and rollback.
Disable new dispatch first during rollback. Preserve existing journals, leases and receipts until reconciliation.
Require a separate decision before pairing real nodes, moving private history, enabling external writes or deploying.
Keep #99 for observation and #101 for providers. Defer learning (#102) and per-ticket machines (#118) until ownership is reliable.
