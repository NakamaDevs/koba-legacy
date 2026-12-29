# Review of K65 and K69

This review read the primary checkout on 2026-12-29. The reproductions used synthetic data and an
isolated test database. They did not change a tracker, release, deployment, or real agent. No browser
was used. The file and line references name the primary checkout at the time of this review.

## Findings

1. **An older policy can report a current ticket as complete.** `lib/koba/delivery/targets.ex:23-55`
   checks the latest source in `read/2`, but `for_ticket/1` skips that check. The latter filters old
   receipts by the supplied revision at lines 79-89. I saved accepted receipts for revision A and a
   later successful program for revision B. `read/2` returned `:stale_policy`. `for_ticket(policy_A)`
   returned `complete`. Both reads must reject or clearly label a result for a superseded revision.
   Add a regression test with two revisions and both public readers.

2. **An incomplete program and a replaced rollback affect the current result.** The query at
   `lib/koba/delivery/targets.ex:58-77` does not check `attempt.finished_at`. A synthetic program
   with `state: done`, `status: 0`, and `finished_at: nil` produced `complete`. The fixture constructs
   this inconsistent state; this review did not prove that normal execution creates it. The filter at
   lines 79-89 also accepts terminal receipts from `old: true` attempts. A replaced rollback changed
   the current result from `complete` to `rollback`. Keep these records in history, but do not use an
   unfinished or replaced attempt as current proof. Test both states and an unknown live agent.

3. **A person cannot correct an incomplete acceptance in the same attempt.** The transition at
   `lib/koba/delivery/targets.ex:175-183` uses the last receipt stage. The decision at lines 219-221
   shows an incomplete `accepted` receipt as `available`. I removed the demo, then submitted an
   acceptance. The result was `available` with `missing: ["demo"]`. A second acceptance with the
   demo returned `:invalid_transition`. Allow a correction, or show a clear retry action that preserves
   the original evidence. A regression test must add the missing evidence without a false completion.

4. **A typed claim is not independent proof.** `lib/koba/delivery/targets/receipt.ex:39-65` validates
   shapes. Lines 74-97 accept a safe demo reference, digest, checks and visible-test outcome as claims.
   `Targets.preview/2` returned `complete` for the synthetic demo receipts without reading a file,
   checking a digest, or contacting an environment. That behavior is a projection, not an observed
   delivery. Label such results `reported` and show the source. Reserve `verified` for a trusted
   producer that checks the artifact, target and observed revision. Test a fabricated demo and a valid
   reference that points to no file. A safe path alone must not prove a demo.

5. **The end-to-end user journey does not exist yet.** `lib/koba/workflow/scheduler.ex:53-86` runs
   synthetic comparisons. The reported result names its environment `synthetic`. A search of the
   primary `lib/` and `priv/` found no producer of `delivery_policy` or `delivery_receipts` and no app
   consumer of `Targets.read/2` or `Targets.for_ticket/1`. The only non-test workflow caller is the
   local Mix task. The K65 and K69 evidence files report synthetic checks, not a shipped artifact or a
   running environment. Do not mark issue-to-release acceptance complete until the actual journey has
   an authorized producer, a ticket view and an observed target.

## Alternative journey

The default view is a list of outcomes. Each row gives the goal, the current revision, the next action,
what is blocked, and the most recent verified target. It shows `unknown` when a live process or target
cannot be checked. It never turns an unknown result into a stopped process or a successful delivery.

A person opens one outcome. A compact path shows five stages: idea, agreed scope, tested change,
delivery, and observed use. The path is a progress view, not a substitute for evidence. Each stage
shows one status and one reason. Each destination has its own status. A store in review can appear
beside a live server. Older revisions and attempts stay behind an expandable history.

The first principal action is **Start or continue**. Koba reads the ticket and existing work. It proposes
scope and checks, then continues the authorized local work. It restores the saved context after a
restart. It does not start a second live session. It stops for a real choice or an action that needs yes.
The second principal action is **Review decision**. It opens the exact diff, checks, requested action,
destinations and missing proof. The person can approve a defined action, answer a question, or add a
specific result. A rejected or absent permission is not an approval.

After integration, Koba shows `delivered` only for a matching receipt. It shows `verified` only after
it checks the running artifact and a visible behavior in the named environment. The report says what
shipped, where, at which revision, and what still waits. Evidence shows its source, time and revision.
It separates an agent statement, a check result and an environment observation. A demo remains a
reported link until its source and revision are checked.

Test the journey on a phone and with a keyboard. Use synthetic systems first. Cover a stale revision,
a timeout after a side effect, a restarted live session, a failed retry, a fabricated receipt and an
unavailable environment. Verify that no state becomes `shipped` from a build alone. For an authorized
real delivery, compare the running artifact identity and visible behavior with the reported revision.
