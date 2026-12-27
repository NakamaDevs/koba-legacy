# K34, part 1: evidence

2026-12-27. All computers, clones, codes, and keys are synthetic. No test used the port 4150, `koba_dev`, `~/.koba`, or
a real session of Rex. The branch was on the newest `main` before the proof.

## One server and two real connectors

[processes.txt](processes.txt) has the output. The server and the two connectors, `atlas` and `birch`, each had an own
home folder, port, and database name, `KOBA_SESSION_PREFIX=test-`, and a false `rex`. A script outside the repository
started the real commands and used the pages with Chromium. Between `birch` and the server was a small network that the
script can stop without a close.

| Criterion | Result |
|---|---|
| K34-AC1 | Both were connected 1.1 seconds after their start, each with its own clones, worktree, and Rex state. A change in a clone was on the page after "Read again" |
| K34-AC2, K34-AC10 | `--add` ran in a pseudo terminal, which did not show the code. No code and no key was in the output of the server or of a connector |
| K34-AC4 | The server closed the connection 0.02 seconds after the confirmation. The connector tried again, got a refusal, and ended after 1.06 seconds. A new start with its key ended too. `atlas` stayed connected. The database had one computer and one state |
| K34-AC5 | The page showed "Not connected since" 28.4 seconds after the network stopped, with the last state. `birch` was connected 5.5 seconds after the network was back, with the new state. After a new start of the server, the same two processes were connected in 1.9 seconds |
| K34-AC12 | Each false `rex` got only `server status --autostart=false` |
| K34-AC13 | `lsof` shows one connection to the server for each connector, no listener, and no connection to a database. `ps` shows no name of a node |

The first run measured the end of the process for K34-AC4, which is 1.05 seconds. The criterion is the close of the
connection, so the script now measures both.

## The pages

Chromium opened them during this proof. No page was wider than the screen, the console had no error, and no request
went to another server.

- The list, with a computer that is not connected: [1280 pixels](computers-1280.png), [375 pixels](computers-375.png)
- One computer: [1280 pixels](computer-1280.png), [375 pixels](computer-375.png)
- The code: [1280 pixels](code-1280.png), [375 pixels](code-375.png). The invented `atlas` used this code, so it does
  not work any more

## The tests

Each criterion from K34-AC1 to K34-AC19 has a test with its identifier in the name.

**Most code came together with its tests, before their first run.** So nobody saw each test fail without the code. To
show that the tests can fail, a copy of the code had these protections off: the end of a code, the close at "Remove",
the check of `Origin`, the right of the visitor, the rights of a private file, the border of a folder, the number of
fields of a message, and the limit of `http://`. Then 16 of the 51 tests in this run failed: K34-AC2, AC3, AC4, AC6,
AC7, AC8, AC11, AC14, AC16, and AC17. With the protections, all pass.

**The tests and the proof found these defects.** All are corrected:

- The name of a folder or a computer could have a new line.
- `/computer/longpoll` gave the status 503. It now gives 404.
- Mix opened a port on 127.0.0.1 for its own messages. The connector closes it.
- A server that did not answer gave the text "unknown POSIX error: timeout". A test first failed with it.

**The parts of `mix precommit` ran:** the compiler with warnings as errors, no unused package, the format, and all
tests in three parts at the same time, each with its own database: 911 tests, 0 failures.

## Limits of this proof

- No computer slept. A network that stops without a close takes the place of it.
- The server and the connectors were on one computer. A connector from another address is not possible before
  [#57](https://github.com/NakamaDevs/koba/issues/57).
- `https://` has a test with a local certificate, and no proof with a real server.

## The text of the ticket for part 2

Koba and its agents did not make this ticket.

> **Title:** Run a step on another computer
>
> Part 2 of #56. Part 1 shows the state of many computers and only reads. With part 2, the owner selects the computer
> where the work on a ticket runs.
>
> **Needs first:** the sign-in (#57), for a computer at another address.
>
> **What it gives**
>
> - Start a step on a computer, follow it, read its result, send a text to its session, and stop it.
> - Keep the result of a step when the connection is lost.
> - Run one ticket on one computer only.
>
> **Decisions that stay** (34 to 38 of `docs/specs/k34-many-computers.md`)
>
> - Each computer connects out with one Phoenix channel and fixed messages. The server is never in a BEAM cluster with
>   a computer of the owner.
> - There is no message "run this command". The computer refuses each message that is not on the list.
> - The computer checks its own rules for a push, a merge, a release, and a deploy. The server cannot permit what the
>   file of the computer forbids.
> - A lost connection does not stop a step. The computer saves the result with an identifier, and sends it until the
>   server confirms it. The server uses each identifier one time.
> - The server refuses a second start of a ticket, also when the first computer is not connected.
> - The work on the computer of the server uses the same code as the connector.
> - Code, transcripts, keys, and logins stay on the computer.
>
> **Criteria**
>
> - [ ] K34-AC21: The owner starts a ticket and selects a computer. The step works in the clone of this computer, and
>   the page of the ticket shows the step and the computer.
> - [ ] K34-AC22: The network stops for 10 minutes, and the step ends in this time. The page says "Not connected since",
>   and not that the step failed. The result comes exactly one time after the network is back.
> - [ ] K34-AC23: A ticket runs on one computer, connected or not. A start on another computer starts no second run.
> - [ ] K34-AC24: The file of a computer forbids a push, a merge, a release, or a deploy. The computer refuses a step
>   that does it.
> - [ ] K34-AC25: The server sends a message that is not on the list, or a command in a field. The computer refuses it,
>   and starts no program.
> - [ ] K34-AC26: The connector starts again with a result that the server did not confirm. It sends this result, and
>   the server uses it one time.
>
> **Before the build:** write the details of these decisions in the spec. Test only with invented computers.
