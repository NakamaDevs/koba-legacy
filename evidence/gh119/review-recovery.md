# Recovery review for #119

2026-12-29. Read the local changes on base `6a1560c` and the K71 repository page.
These are code paths. The examples are proposed tests. No worker, tracker or terminal received a command.

## The overnight path

**1. Add a repository.** Start with one search across the connected computers. Show one card for each clone.
Choose the only healthy match. Ask for a choice when two copies have different heads or settings.
Read the default branch, tracker, worktrees, checks and delivery policy from the selected copy.
Show one preview with the source of each value. Save the workspace and pin its version.
Keep the draft if the inventory changes. Show only the changed field.

**2. Leave the work.** Select the tickets and press **Start local work** once.
Use the saved computer, a private worktree, two local checks at a time and a fixed cost limit.
Show the exact revision and what can run. Give the owner a choice only for a missing decision or an external action.
A local profile must not authorize a push, release or deployment. Respect the rules of K23.
Give each ticket a time limit and a place in the queue. Keep unrelated work moving when one ticket waits.

**3. Return to one summary.** Show three groups on Home. Use **Needs you**, **Working** and **Ready to verify**.
Show the last confirmed check, the next action and the time of the last pulse. Link each row to its ticket.
For an uncertain operation, offer **Check again** and **Open evidence**. Keep the original reservation.
Give the owner one list of related questions. Require a separate decision for trust or permission.

**4. Open a ticket.** Show the goal and the current result first. Show each parallel part on its own line.
A join shows which result it still needs. The thread keeps the attempt, decision, evidence and exact source together.
Fold earlier attempts under the current result. A correction shows the failed check and the new check together.
Keep the complete history and the 20-step view under **Details**.

**Cut.** Remove repeated setup forms, raw JSON from the main path and the permanent list of steps.
Move server addresses, budget details and terminal keys to the relevant exception.
Show a direct link to the selected copy and the recovery action. Avoid a second setup in Agents.

**Acceptance.** Start three tickets from a saved repository. Close the browser.
Interrupt one node, exhaust a second ticket's budget and finish the third.
On return, the owner must see one recovery action, one budget decision and one result.
The owner must never need to search a terminal or repeat setup to identify a worker.

## P0. A program can run twice

[Server](../../lib/koba/work/server.ex#L141) resumes every open run with steps.
[Runner](../../lib/koba/work/runner.ex#L1442) starts an open program again in the default engine.
[Jido is optional](../../lib/koba/flow/engine.ex#L20). A custom release can succeed before Koba saves its result.
A restart can run it again. Even the durable recovery reads the current program list
[here](../../lib/koba/work/runner.ex#L1282). A changed list can hide the action that started.

**Change.** Save the exact program, source, effect and operation ID before launch. Reconcile an unknown result first.
Keep the place and hold the action if Koba has no proof.

**Test.** Lose the receipt for a custom release. Change the instructions. Restart each engine.
The destination must have one release and the ticket must show the unknown result.

## P0. Recovery can take the wrong pane

[Runner](../../lib/koba/work/runner.ex#L1418) searches by tab name.
[Rex](../../lib/koba/work/rex.ex#L165) takes the first match and the focused block.
[Runner](../../lib/koba/work/runner.ex#L747) then saves this block as the agent.
A person can focus a second pane or give two tabs the same name. A later stop can close that pane.

**Change.** Require a launch receipt for the node, session, window, block and attempt.
Use the name only to find candidates. Hold an ambiguous result. Show the candidates on the ticket.

**Test.** Lose the launch reply. Add a second tab with the same label and a second pane.
No automatic attachment, key or close can affect either candidate.

## P1. A server restart can leave live work outside the queue

[Application](../../lib/koba/application.ex#L75) keeps the task supervisor separate from the work server.
[Server](../../lib/koba/work/server.ex#L144) marks all open single headless runs interrupted on its own restart.
The old task can still work. The old server also loses its process map.
[Runner](../../lib/koba/work/runner.ex#L1442) can start an open step a second time.

**Change.** Recover the live worker and its place first. Show the last pulse and the evidence of ownership.

**Test.** Stop only the work server during a slow program. The next server must find one worker and one place.

## P1. An answer can disappear from the next step

[Server](../../lib/koba/work/server.ex#L395) commits the answer before it starts the next worker.
Only the API path changes a waiting run to starting in that transaction.
[Runner](../../lib/koba/work/runner.ex#L1226) leaves a waiting run alone in the default engine.
A stop after the page saves an answer can leave a run with no open question and no next step.

**Change.** Store a pending wake with the answer for every entry point. Consume it once after recovery.

**Test.** Stop after the commit and before worker creation. Restart. The answer must advance the run once.

## P1. A missing launch can wait forever

[Runner](../../lib/koba/work/runner.ex#L739) saves only a message after Rex loses its reply.
[Server](../../lib/koba/work/server.ex#L787) omits a Rex run without a session.
[Runner](../../lib/koba/work/runner.ex#L970) skips an attempt without a block.
[WorkHook](../../lib/koba_web/work_hook.ex#L65) turns an unknown tab list into an empty list.

**Change.** Keep a visible recovery state. Recheck the same node with a time limit.
Preserve the last confirmed IDs. Link directly to the affected attempt from Home and Agents.

**Test.** Disconnect Rex during the first launch. Reconnect after ten minutes.
One known worker must resume. An unknown worker must stay on hold with a reason.

## P1. The selected copy can change between screens

[K71](../../lib/koba_web/live/repositories_live.ex#L74) saves a registry entry from a fresh preview with an empty path.
[Work](../../lib/koba/work.ex#L905) uses the old configuration or the first matching clone.
[Agents](../../lib/koba_web/live/agents_live.ex#L34) saves the server and folder without checking the clone.
A person can save a root and then start a ticket in another copy.

**Change.** Pin the root, clone identity, revision and settings version when the owner approves the plan.
Show one summary before start. Block a mismatch and keep the draft.

**Test.** Select the second of two clones. Change the saved root before dispatch.
The queue must hold the ticket and show both paths. It must never select the first clone.

## P2. A terminal decision needs its own identity

[WorkHook](../../lib/koba_web/work_hook.ex#L198) sends keys by run ID.
[Work](../../lib/koba/work.ex#L314) checks the trust text again but the current pane can differ from the displayed one.
A stale browser can send an answer to the next prompt.

**Change.** Show the exact pane, repository, prompt and time. Bind each decision to the prompt and attempt.
Keep trust and permission decisions with the owner. Group routine questions before the first blocked step.

**Test.** Change the active pane after the owner opens the question. Reject the old answer.
A second click on the original decision must have no effect.
