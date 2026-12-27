# K31: evidence

2026-12-27. All tickets, questions, and keys are synthetic. No command, test, or page used the port 4150 or the
key of the owner.

## The gate stays closed

`K31-AC5` in `test/koba/runner_test.exs` goes the whole way: a real repository, the real `priv/work/gate.pl`, a
false Claude, and requests with the correct key. The API refuses each answer with 409 and `only_page`. The question
stays open, the input of the gate has no yes, and the real gate refuses the same action again. Then "Do it" on the
page permits it.

To show that this test can fail, the check in `Koba.Work.Server` was off for a moment. Both tests of K31-AC5 and the
test of K31-AC6 for the function then failed, because the answer was accepted. With the check, they pass.

The review found a gap: the gate refused a control file, and an API stop came before Koba read this line. Then
`koba start` made a new run. Two tests of K31-AC7 show this order, one in `api_act_test` and one in
`permission_test`. Both failed before the correction, and both pass with it. Koba now starts nothing from the API
when it did not read the end of the last action.

The second review found one more order. After two actions that hang, or four without a result, Koba asks a limit about
the last one. This question hid the state of the action, so an API stop or the answer "Stop" let `koba start` make a
new run. The test "a limit about an action without a result does not hide it" in `permission_test` failed before the
correction, and it passes with it. When Koba read a result that is not a refusal, the API can still start the ticket.

The third review found the status 10 of an action that waits: a later try that hangs kept it, and it looked like a
result. The rule is now the other way around. `Koba.Work.Permission` says which states permit a start from the API, and
each other state refuses. This closed more orders that no review named:

- An action without a known end in an earlier step, for example 12, when a later action in step 16 is done.
- A gate that ended without a decision, for example with a signal.
- A refusal with two conditions, when only the second one needs the owner.
- The same refusal again, when the run ended before Koba asked the owner.

The tables of decision 11 are also in `permission_test`. It tests each state, each decision of the gate, each status
from 0 to 255 and none, each reason of a question with each end, and the moments of the stop. It also compares its tables
with the spec. To show that the tests can fail, three parts of the rule were changed for a moment: status 10 as a
result, only the last action of the run, and no look at a refusal that comes again. Each change made at least one test
fail.

## The commands

[commands.txt](commands.txt) has the output of the real `bin/koba` against an own server on the port 4197, with its
own home folder and `KOBA_SESSION_PREFIX=test-`. It shows:

- a start, a wait that ends with 8 for a question, the answer, and a second answer with the status 10;
- a start of a ticket that the last read did not have;
- a question of the gate: `koba answer` gives 10. After `koba stop`, `koba start` also gives 10.

## The pages

Chromium opened the pages at 1280 and at 375 pixels, with the same server. No page was wider than the screen, the
console had no error, and no request went to another server.

| Picture | What it shows |
|---|---|
| [tickets-1280](tickets-1280.png), [tickets-375](tickets-375.png) | A click on "Read now" in the wide page. Both open pages got ticket 4 without a reload, and both say when the next read can start |
| [ticket-1280](ticket-1280.png), [ticket-375](ticket-375.png) | An answer from the API at step 4 |

The button came back by itself 60 seconds after the read.

## The slower pages

**The cause is the code reloader of the development mode.** For each page, it looks at each application, and Ash
brought 11 more: 103 in place of 92. The page itself does the same work.

Two copies of the code ran in turns, v0.22.1 (old) and v0.23.1 (new), with the same database. The application of v0.23.1 is the same as in v0.23.0. The database had 12 repositories with
300 tickets, and a run with 7 attempts. The computer had other work, so the table has the time of the fastest tenth,
which this work disturbs less. The reductions count the work of the request itself, without its other processes.

40 requests for each page, 2 rounds:

| Page | Before the page, old | Before the page, new | The page, old | The page, new | Reductions of the page, old and new |
|---|---|---|---|---|---|
| Home | 19.1 and 19.1 ms | 20.2 and 20.4 ms | 10.4 and 9.4 ms | 9.5 and 8.2 ms | 347k and 346k |
| Tickets | 18.3 and 19.1 ms | 20.7 and 20.3 ms | 83.4 and 82.2 ms | 84.3 and 84.3 ms | 1,770k and 1,774k |
| One ticket | 19.8 and 20.0 ms | 21.1 and 21.5 ms | 12.1 and 13.8 ms | 11.0 and 10.3 ms | 149k and 150k |

Each part before the page, 120 calls, 3 rounds:

| Part | Old | New | Change |
|---|---|---|---|
| `Phoenix.CodeReloader` | 14.4 to 15.2 ms | 16.3 to 17.5 ms | +2.0 to +2.2 ms |
| `Phoenix.Ecto.CheckRepoStatus` | 2.7 to 3.0 ms | 3.1 to 3.7 ms | +0.4 to +1.0 ms |
| `KobaWeb.Api`, `Plug.Static`, and `Phoenix.LiveReloader` | 0.0 ms | 0.0 ms | None |

Two earlier measurements showed nothing: the median time of a reload moved from 51 to 152 ms with the load of the
computer, and a profile of 5 reloads gave 13.8 ms (old) and 13.3 ms (new), which is too coarse.

**There is no correction in this release.** Each one changes how the development server gets new code or new
migrations, and the owner uses this server each day. The text for a new ticket:

> **Make the pages of the development server faster.** For each page, `Phoenix.CodeReloader` takes about 16 ms and
> `Phoenix.Ecto.CheckRepoStatus` takes about 3 ms. For Home, this is two thirds of the time. Decide if the server
> of `mise run server` needs them: without them, a change of the code needs a new start of Koba. One way is a
> variable that puts them on for the work on Koba. Measure with the same pages before and after.

## Found during the work

- An open page did not show an answer from another place when the agent already worked. Now the process that saves the
  answer tells all pages. The page test of K31-AC8 failed before the correction.
- `koba stop` said that the run was stopped before it checked that the answer was JSON. K31-AC21 found it.

## Tests

The parts of `mix precommit` passed: the compiler with warnings as errors, no unused package, the format, and all
tests, 799 with 0 failures. The tests ran in parts at the same time, each with its own database. The first run of one
part did not compile, because a new function of the fixture had the name of a function in `api_test`. After the
correction, this part ran again completely.

Most tests failed before their code: 11 in `api_act_test`, 8 for the permission, the evidence, and the form, 16 for
the commands, and 8 for "Read now".

## Not tested

- A real tracker, a real Claude, a real Rex, and the Koba of the owner.
- `mise run verify` as one command. This is step 9.
- A restart of a complete Koba during `koba wait`. The test stops the server on the port, gives errors there, and
  starts it again.
- For these tests, the code came first or at the same time, so nobody saw them fail: `once_test`, and the new cases
  in `api_test` and `koba_web/api_test`.
