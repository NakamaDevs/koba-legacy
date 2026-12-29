# What changed while I was away?

[Stories](stories.md) · [Examples](examples.md) · [Data flow](data-flow.md) · [Terms](../../CONTEXT.md)

This is a design proposal for [#119](https://github.com/NakamaDevs/koba/issues/119).
All examples use synthetic records. The proposal describes behavior to test.

**The owner can stay away for two days.** Koba must detect work, repair failures, deliver and check the result without a visit.
Opening Koba changes what the owner knows. It must never cause work to advance.

## Pass 1. Start at the end

### Wednesday, 08:00 · The phone

I have a few seconds. The first result says **Import resumes**. The server runs 1.8.1.
I see **300/300 rows**, a demo thumbnail and the time of the check. The phone release still says **In review**.
I know what customers can use. I can put the phone away. Koba keeps checking the store.

I tap the result. The demo shows a connection loss, the saved edit and the completed import.
The before and after recordings identify the exact changes. A short line explains that Koba fixed a lost row.
I can expand that line to see both attempts. I never have to read a terminal to understand the result.

### Wednesday, 08:01 · Optional direction

The same view on a desktop keeps the list next to the result.
I see that an urgent fix is still running. A second change is due today. The time of the last check matters.
I can remove the priority filter, widen the cycle, search for an issue or focus on one repository.
Back returns to the same list, scroll position and selection, even if a result moves while I read.

I can change a priority or the expected outcome. Koba recalculates the affected work and records why.
If I change nothing, work continues. I never have to approve the plan or renew it in the morning.

### Rewind · What happened without a visit

On Monday a permitted source reported that a connection loss stopped an import.
Koba resolved the workspace, repository and original thread. Studio and Lab both have an Orbit #41.
Only Studio owns this request. Koba preserved an edited local copy and used an isolated copy of the intended revision.
It found the tests, repository instructions and prior evidence. It needed no setup screen.

Koba turned “fix import” into a check. Disconnect after row 180. Preserve an edit. Finish with 300 distinct rows.
Changing the file format stayed outside the goal. Existing behavior resolved the duplicate rule.
Koba kept the scope, examples and definition of done with the outcome. The plan could change with new evidence.

Jido started independent branches when their inputs were ready. Two Rex panes coordinated separate microVMs on eligible hosts.
Both candidates used the same base, data and checks. One was faster but lost a row. Koba rejected it.
The phone check then exposed a defect in the other candidate. An agent replayed the disconnect and wrote a failing test.
It repaired the checkpoint, ran the test again and verified the final revision.
Independent documentation work continued throughout. A changed revision invalidated the release checks that depended on it.

The local tracker connection failed. A provider reached its quota. A worker stopped reporting progress.
Koba continued local checks, selected an eligible profile or waited for its reset, and inspected the worker lease.
After a coordinator update, it found the original Rex attempt and recovered the saved result.
A second host continued independent work. No one selected a provider, restarted a session or checked a box.

The delivery program verified the release evidence and published the approved change once.
A server reply was lost. Koba reconciled the original operation and checked the running revision.
It repeated the import on that server. The package passed a clean install. The store acknowledged only submission.
After the tracker returned, Koba synchronized the pending update once.
It verified that changes and evidence survived outside the guests before releasing their storage.

A separate preview rolled back from b3 to b2. A late b3 receipt arrived.
The result still showed b2 in service. The repair stayed attached to b3. A rollback cannot rewrite history.

## Pass 2. Test three ways to enter the same work

| Question | Opening view | Where it fails | Correction |
| --- | --- | --- | --- |
| What changed since my visit? | Newly usable changes and recoveries | An old urgent failure can disappear from a quiet day. | Keep one current cycle risk visible. |
| Will this cycle finish? | Outcomes ranked by urgency and due date | A closed ticket can hide a release that never arrived. | Count required destination checks. |
| Which version can customers use? | Live results by destination | A failed candidate can hide a working installation. | Show observed version and candidate separately. |

Test the same evidence in all three designs. The questions need different ordering and counts.
A delivered version can appear on two platforms. A result can span two repositories.
Neither count equals the number of completed outcomes. Never add the three totals together.

**Preferred starting point.** Lead with verified changes. Keep the cycle close. Show the destination on the result.
Use one selection and one evidence view. A phone uses the full screen for proof.
A desktop can retain the list beside it. A query or deep link opens the same result on either device.

### What the earlier design got wrong

The first draft required a nightly start and a morning answer. Both manufactured work for the owner.
An unattended cycle must survive a missing browser, a restart, a quota wait and a real failed verification.
The queue is an implementation detail. Watching a replay is optional.
A mandatory list of twenty steps would repeat unrelated work and obscure the actual dependencies.

Keep the existing tools available in context. A repeated task creates or checks outcomes.
A repository policy supplies defaults. An administrator can inspect or change it separately.
A missing capability affects only the dependent operation. No configuration wizard belongs in the normal path.

## Pass 3. Try to break the plan

| Change one fact | Required response | Evidence of a defect |
| --- | --- | --- |
| No browser opens for 48 hours | The same work finishes as with a connected reader. | A timer or job depends on LiveView. |
| Three operations fail | Isolate affected causes. Continue eligible work. | The entire queue stops. |
| One provider reaches its limit | Use an eligible alternative or wait for its reset. | Unrelated accounts wait too. |
| The phone check fails on revision A | Reproduce, repair and verify B. | The release uses proof from A. |
| A receipt is missing after restart | Reconcile the original operation. | A duplicate publication or routine question. |
| A source stops reporting | Keep the last observation and its age. | An empty list implies success. |
| The same issue number exists twice | Keep history, policy, changes and evidence in scope. | Another workspace appears in the result. |
| A platform review is open | Check again when the source changes or the timer fires. | A request to approve the review. |

A failed strategy is evidence. Koba changes the approach, consults prior repairs and gets an independent assessment when needed.
It can isolate a blocked dependency and arrange its next check. Changing a limit or granting access is never a repair.
Only an indispensable human choice with no viable path left may interrupt the owner.
Keep the evidence, failed approaches, exact choice and recommendation together. Group repeated reports once.
This edge case is outside the default journey. All other work continues.

## Pass 4. Measure what a reader can learn

Use the [data model](data-flow.md) to compare the same 48 hours. Rotate the opening view between readers.
Ask which change works, where it works, which destination is still waiting and what recovered automatically.
Then ask for the failed attempt and its successful replacement. Do not explain the interface first.

Target a five-second first read, one tap to proof and zero forced actions.
Record time, wrong answers, taps, stale claims and cross-workspace errors separately.
A scripted test can check zero required interaction and layout. It cannot measure comprehension.
