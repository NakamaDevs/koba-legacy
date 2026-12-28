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

## The corrections after the review

The review had eight findings. All are corrected, and each one has a test. The new tests also ran with the code from
before the corrections:

| Finding | Correction | With the old code |
|---|---|---|
| K34-AC10: an error in the page wrote the code to the log | `Koba.Computers.NewCode` hides the text from `inspect/1` | The test fails, with the invented code in the log |
| K34-AC9, AC12: `log.showSignature` started a program, and its text went into the time | `--no-show-signature`, and only a correct time | The test fails |
| K34-AC12: `git status` started the filters of a clone | Each filter has an empty program. A submodule is not opened, because its Git would not get this | The test fails |
| One `.git` file that cannot be read ended the read of all clones | The connector skips the folder and says so. A failed read gives `refused` with `read_failed` | The test fails |
| A Git that hangs stopped all later reads | Limits: 30 s for a command, 2 minutes for a clone, 4 minutes for a read | Not shown: the test uses the new limits, and the old code has none |
| The page said "no changes" when `git status` failed | The number is null, and the page says "not known" | The test fails |
| K34-AC7: `skip: ["Old"]` did not skip `old` on macOS | The connector compares the names on the disk, and warns about a missing name | The test fails |
| An old error was in a new dialog | "Add a computer" makes a new form | The test fails |

A second problem was near the third finding: with a broken clone, Git looks for a clone in the folders above it. It
does not do this any more.

A server on port 4573 and a real connector, with own home folder and database, had a good clone, one with a broken
index, one whose Git waits without an end, and a folder `Old` with `skip: ["old"]`. The state had the first three, and
not `Old`. Chromium showed them without an error and without a page wider than the screen:
[1280 pixels](not-known-1280.png), [375 pixels](not-known-375.png). After a wrong name, "close" and "Add a computer"
showed an empty form without the error.

`mise run verify` passes after the corrections: 922 tests, 0 failures.

**Seen, and not changed:** after a wrong name, the key Escape did not close the dialog in Chromium. The button "close"
did. The dialog is a component of SaladUI.

## The corrections after the second review

The review had six findings. All are corrected. The new tests ran first with the code from before the corrections:

| Finding | Correction | With the old code |
|---|---|---|
| A test of K34-AC7 and K34-AC8 failed one time in `mise run verify` | The test waits for the answer to a last message, so the connector got all requests before it | With a delay of 0.3 s in the channel and a second `read`, the old wait failed with the same error (`read_at` changed). The new wait passed |
| "Last commit: none" when `git log` failed | `last_commit_at` is `"none"` only when Git says so. Null is "not known", also in the list of computers | The test fails |
| Ctrl+C at the question for the code used the code | The command ends, and nothing goes to the server. The code still works | The test fails: the computer was added |
| K34-AC12: a filter with an empty name, or with a name that is not UTF-8, started | The empty name gets an empty program. With the other name, `changes` is null | Both tests fail |
| K34-AC14: single clones made a state without a limit | The server refuses a clone that makes the state larger than one message can be: 2,000 clones and 1,000,000 bytes | Both tests fail |
| K34-AC7: `core.worktree` outside the folders was read | The connector compares the real work folder of each clone and worktree. Outside, `changes` is null | The test fails |

A server on port 4574 and a real connector, with own home folders and an own database, had four clones: a good one, one
without a commit, one with a broken branch, and one with `core.worktree` outside the folders. Chromium showed them without
an error and without a page wider than the screen: [1280 pixels](last-commit-1280.png),
[375 pixels](last-commit-375.png).

`--add` also ran in a pseudo terminal. There, Erlang gets the first Ctrl+C and shows its own menu, as for each Mix command. A
second Ctrl+C ended the command. No computer and no key was there, the terminal showed the typed text again, and the same
code then added the computer.

`mise run verify` passes after these corrections: 927 tests, 0 failures.

## The corrections after the third review

The review had two findings. Both are corrected, with the same causes in other places. The new tests of the connector ran
first with the code from before the corrections, and failed. The two tests of `Koba.Computers.Message.acceptable/1`
failed there because this function did not exist. The test of the text "no known branch" came after its code.

| Finding | Correction | With the old code |
|---|---|---|
| One value that the server refuses stopped the complete state | The computer checks each field with the rules of the server, from one place in `Koba.Computers.Message`. A bad value is null | The server refused the state |
| A worktree that Git lists two times stopped the complete state | It is there one time. Its branch comes from its folder, because the list of Git can have the branch of the old entry | The state had the wrong branch |
| K34-AC7: an old entry showed a worktree of a clone outside the folders | The connector reads a worktree only when its Git folder belongs to this clone. The test also has an independent clone, a normal folder, and the clone itself at this path | The state had the worktree |
| The same cause: `commondir`, or links as from `git-new-workdir`, gave a clone the branches of a repository outside | Such a clone is not in the state | Both clones were in the state |
| The same cause: more than 2,000 clones | The connector sends `refused` with `file_error`, and its terminal says why | The server refused the state without a clear reason |

A server on port 4575 and a real connector, with own home folders and an own database, had six clones: a good one, one
with a branch of 605 characters, one with U+0085 in its branch, one with a GitHub name of 101 characters, one with a
worktree that Git lists two times, and one with an old entry for a worktree of a clone outside. All six were on the page,
and nothing of the clone outside. Chromium showed them without an error and without a page wider than the screen:
[1280 pixels](bad-values-1280.png), [375 pixels](bad-values-375.png).

`mise run verify` passes after these corrections: 936 tests, 0 failures. `main` had no new commit.

## The corrections after the fourth review

The review had five findings. All are corrected. The new tests ran first with the code from before the corrections:

| Finding | Correction | With the old code |
|---|---|---|
| An empty line in the path of a worktree ended the read of all clones | The connector uses `git worktree list --porcelain -z`. The other clones arrive, and the page says "Worktrees not known" at this one | The test fails, with the same error |
| A named pipe called `.git` stopped the read without an end | Koba reads `.git` and `commondir` only when they are regular files. The pipe stopped all use of files in the program, because Erlang has one process for them | The test fails |
| The text "Worktrees not known" did not name all causes | It also names a worktree whose name Koba cannot send, and more than 2,000 worktrees | The test fails |
| A worktree outside that Git lists two times counted as two | Each folder counts one time | The test fails: 2 in place of 1 |
| Nothing said that a submodule as the folder of the file gives an empty state | The rule stays. The spec and `README.md` say it, also for a worktree. A test keeps it | The rule is the same, so the test passes |

**The test of K34-AC7 and K34-AC8 failed one time again,** in a run of a part of the tests. The connector in the tests
waited only 300 ms for the answer to a sign of life. On a busy computer, it then connects again, and a new connection
makes a read that the test did not ask for. A forced new connection in this test made it fail three times out of three,
at an earlier line than the first time. So this is the probable cause, and not a proved one. Now only the test of the
lost network has the short time.

A server on port 4576 and a real connector, with an own home folder and an own database, had a good clone, one with an
empty line in the path of a worktree, one with a worktree outside that Git lists two times, and a named pipe called
`.git`. Chromium showed the three clones without an error and without a page wider than the screen:
[1280 pixels](worktrees-1280.png), [375 pixels](worktrees-375.png).

`mise run verify` passes after these corrections: 939 tests, 0 failures. `main` had no new commit.

## The corrections after the fifth review

The review had three findings. All are corrected. The new tests ran first with the code from before the corrections, and
failed:

| Finding | Correction | With the old code |
|---|---|---|
| K34-AC7: links of `refs/heads` or `reftable` gave a clone the data of a repository outside | The connector checks both folders and each link below them, and also `config.worktree` and `worktrees`. Such a clone is not in the state | Eight invented clones with such links were in the state |
| The same cause: a worktree with a link of its own `reftable` | The connector does not read this worktree | The state had the branch `private` of the clone outside |
| A worktree outside whose folder is gone counted | The connector does not count an entry that Git calls `prunable` | 2 in place of 1 |
| "Read again" of one clone moved the clones on the page | The clone stays at its place. A clone that is new comes last, until the next complete state | The order changed |

A worktree whose own `HEAD` is a link needs no check: Git refuses to read it.

No page changed in this round, so nobody looked at one in a browser again. The test of the order reads the saved state,
and the page shows the clones in that order.

`mise run verify` passes after these corrections: 943 tests, 0 failures. `main` had no new commit.

## The corrections after the sixth review

The review had two findings. Each cause now has one rule. The new tests ran first with the code from before the
corrections, and failed:

| Finding | Correction | With the old code |
|---|---|---|
| K34-AC7: behind a link that stays inside, a second link went to a clone outside | With a link in the branch data of a clone or a worktree, the connector reads nothing there with Git, and does not look behind the link. When all links stay inside, the clone is there as not known. When one goes out, the clone is not in the state, as before | The state had the time of the last commit outside |
| K34-AC14: the server saved a time that the page cannot show, so the page of the computer had an error and no "Remove" | Both sides accept only the years 1970 to 9999 in UTC, from one place. The page shows "not known" for a wrong time in an old row | The page had the same error, with 1900 |

The rule for links looks at `HEAD`, `config`, `config.worktree`, `packed-refs`, `commondir`, `worktrees` with its
entries, and `refs` and `reftable` with all below them. A test has each of these names, the proved case, and two
circles. `lib/koba/connector/state.ex` is 5 lines shorter. A clone whose tool makes such links, or a `HEAD` that is a
link, is now "not known". Before, the page showed its state.

A server on port 4577 with an own database showed what the connector reads in a good clone with two worktrees, one of
them with a link, in a clone with a link inside, in one with a circle, and in one with a link that goes out. The last
one was not on the page. This time, a script saved the state, and no connector process ran. A second computer had an old
row with the years 1900, 1970, and 9999. Chromium showed both without an error and without a page wider than the
screen, and "Remove" removed the second one: links in [1280 pixels](links-1280.png) and [375 pixels](links-375.png), the
old row in [1280 pixels](old-row-1280.png) and [375 pixels](old-row-375.png).

`mise run verify` passes after these corrections: 947 tests, 0 failures. `main` had no new commit.

## The correction of step 14: Tailwind in a clean copy

`checks:setup` failed in a clean copy with `bad_cert,max_path_length_reached`. This ticket did not cause it. GitHub now
sends 3 certificates between its own and the root, and the package `tailwind` 0.5.2 accepts 2. Three connections with
`depth: 2` failed, and connections with 3 and with 10 were good. `registry.npmjs.org`, for esbuild, was good with 2.

Version 0.5.3 corrects it, but it came on 2026-12-28 (UTC), and a package must be 7 days old. So `mix.exs` gets the
file with Req, which checks the certificates and accepts 4, and compares it with `sha256sums.txt` of the release.
Remove the function on or after 2027-01-04, with an update to 0.5.3.

In a clean copy, `checks:setup`, `checks:static`, and `checks:assets` then ended with 0. `mise run verify`: 947 tests,
0 failures.

## Acceptance of the release

2026-12-28, with the commit `5d0c987` of the tag `v0.26.0`.

**The Koba of the owner on port 4150 does not have this version yet.** Its program started on 2026-12-27, before the
release, and its checkout is 11 commits behind `origin/main`. The owner said not to touch this port, `koba_dev`, or
`~/.koba`. So this step sent no request there, and did not update this Koba or start it again.

So a new clone of the tag, from GitHub, ran on port 4591. It started with `scripts/server.sh`, as the Koba of the owner
does, with all its background programs. It had an own home folder and an own database. One line of `config/dev.exs` was
different: the name of the database. It had no token, and a false `gh` and `rex`. Two real connector processes used it:

- `real` read **the real clones of the owner on this computer**. Only the numbers are here.
- `birch` had an invented clone, and a small network that the script can stop.

| Check | Seen |
|---|---|
| K34-AC1 | The page showed 104 real clones and 214 worktrees 28 s after the start of the connector. "Read again" needed 33 s, with other work at the same time. `birch` was there after 1.7 s |
| The values of the 104 clones and 214 worktrees | Compared with Git: 2 are different, and both are correct. Git calls one clone `bare`, so it has no branch and "changes not known". The other one has no commit, so it has "none" |
| K34-AC9 | Only the fields of decision 26. No absolute path, no address of a remote, and no start of a GitHub token in the state |
| K34-AC12 | 9,733 files in 111 Git folders, all without `objects`, had the same size and time after the first run. After the last run, one was different: another program keeps its sessions there. The false `rex` got only `server status --autostart=false` |
| K34-AC2, AC3 | Two computers came with a code. A used code added nothing. The keys have the mode 600, and the database has only hashes |
| K34-AC4 | "Remove" closed the connection in 0.04 s. The connector ended after 1.3 s and could not connect again. The other computer stayed |
| K34-AC5 | After a stop of the network, `birch` was "Not connected since" with its last state, and it was back 8.6 s after the network. After a new start of the server, both were connected in 0.9 s |
| K34-AC8, AC17, AC18 | The files of the computers stayed the same. A foreign `http://` address ended the connector. A second connector with the same key ended the older one |
| K34-AC10 | No code and no key in the logs of the server and the connectors, or in the database |
| K34-AC11 | An `Origin`, another `Host`, and a header of a proxy gave 403. No key, a wrong key, and the key of the API gave 401 |
| K34-AC13 | Each connector had one connection, no listener, and no database. The server listened only on 127.0.0.1 |
| K34-AC14, AC15 | HTML in a branch was plain text. A new Koba had no computer and no file of a connector |
| The pages | At 1280 and 375 pixels, no page was wider than the screen. The only errors in the browser came from the new start of the server |

The server, the databases, and the folders are removed.

**Found: without `TERM`, or with `TERM=dumb`, the terminal shows the code during `--add`.** The text of the command says
that it does not. With `TERM=xterm-256color`, it does not show it. The code works one time and for 10 minutes, and it was
not in a log. This step changes no code, so the defect is open.

**Not seen:** the new version on port 4150, with its real database. The owner must update and start this Koba first. The
update adds three tables and changes no other one. Also not seen: a real sleep, a real `rex`, a second real computer, and
the messages of K34-AC6 and K34-AC7 from a wrong server, which only the tests send.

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
