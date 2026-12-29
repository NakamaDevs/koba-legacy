# K55: one true state for each ticket

Spec: [k55-one-true-state.md](../../docs/specs/k55-one-true-state.md). The table in [PLAN.md](PLAN.md) names the test of
each criterion.

**This ticket is not done.** K55-AC10 needs the Koba of the owner after the release, and nobody looked at it yet. Until
then #112 and #39 stay open.

## The pictures

Chrome 1280 and 375 pixels wide, 2026-12-29, with invented tickets, false `rex` and `claude`, and an own database. No page
has a horizontal scroll, and Chrome showed no error.

| Picture | What it shows |
| --- | --- |
| `open-1280.png`, `open-375.png` | All steps ended and one criterion is open: the state, the criterion, its reason, and the words of step 19 |
| `closed-1280.png`, `closed-375.png` | A closed ticket whose run failed: only "done". The old error is in the history |
| `gone-1280.png`, `gone-375.png` | A run without its worktree: "Start again", and no "Go on" and no "Send" |
| `scope-1280.png` | The question after Triage left out a criterion |
| `message-1280.png` | A message whose start failed: the error, and the words in the field again |
| `home-1280.png`, `tickets-1280.png` | The same state on Home and on Tickets |

In Chrome, a second press of "Read now" said "Koba read this ticket a moment ago. The next read is possible in 9 seconds."
The page without a worktree said "Go on to try it again" at first, without such a button. The look found this, and the
text and its test are corrected.

## The stored data

`test/support/stored_runs.json` has the stored runs of #58 and #38, without a path of a computer or a private name.

## Texts of Rex that are invented

Nobody could get these errors from the real Rex in this step, because this session must not use it. So the tests have
invented texts, and Koba only shows them and reads nothing from them:

- "no Rex server" and "Rex did not answer", for a start that fails
- "the server does not answer" and "no such file", for a look at another computer

A look at another computer copies a file with the real command. Nobody tried it against a second real computer.

## Older tests that changed

The rules changed, so these tests changed with them:

- K1-AC14, K21-AC13, K23-AC33, and K54: "done" needs a proof for each criterion
- K29-AC5, K29-AC15, K31-AC3, K31-AC4, K31-AC11, and K31-AC13: the new fields, the status 11, and a ticket that Koba reads
  by its address
- Tests with a run that goes on now have a real worktree, because Koba refuses a run without one

## Limits

- When a person closes a ticket while a step works, this step goes on until it ends.
- A push that still works when the ticket closes counts as the push that closed it.
- `test/koba/flow/queue_engine_test.exs` (K54-AC3) failed one time, with a load of 99 on the computer and a wait of 27
  seconds for the database. It passed alone.
