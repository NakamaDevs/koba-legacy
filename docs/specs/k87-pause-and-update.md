# K87: Pause, continue, set aside, and update, without a wait for a step

Issue: [#159](https://github.com/NakamaDevs/koba/issues/159). Release: the next one. State: in work.

## Goal

A person or a program can pause agents, continue them, take a ticket out of the way, and update Koba. No action waits for
the end of a step. The owner asked for this on 2026-12-29.

## Words

- A **paused** run is open, but no program of it works. Its worktree, its conversation, and its step stay.
- A ticket that is **set aside** is paused and out of the order of the queue. Koba continues it only after "Bring back".
- An **action program** is the program of step 12, 16, or 17. It pushes, merges, releases, or deploys.

## Decisions

**The actions**

1. **There are seven new lines in the list of [K84](k84-act-through-mcp.md).** So MCP, the API, and `koba act` have them. The
   page has a button for each one, and calls the same function.

   | Action | Needs | Can have | What it does |
   |---|---|---|---|
   | `pause` | the ticket | | Pauses the run of the ticket |
   | `continue` | the ticket | `message` | Continues the paused run |
   | `pause_all` | | | Pauses the queue and all agents that work on tickets |
   | `continue_all` | | | Continues what `pause_all` paused |
   | `set_aside` | the ticket, `why` | | Takes the ticket out of the way, and lets the next one start |
   | `bring_back` | the ticket | | Puts the ticket back at its step |
   | `update` | | `version`, `confirm` | Updates the local Koba to a release |

2. **Each action answers in less than 10 seconds,** also when Rex or a program does not answer. The answer has a `state`: the
   action is done, or it started. The page, the read of the ticket or the queue, and `koba status` give the later state.
3. **The same action a second time changes nothing,** and gives the present state.
4. **Permission.** `pause`, `pause_all`, and `set_aside` start no work of their ticket, so no question and no limit of
   the cost refuses them. `continue`, `bring_back`, and `update` follow the rules of `start`
   ([K31](k31-act-from-outside.md) decision 11). `continue_all` leaves a run paused when these rules refuse it, and names
   it. An agent that Koba started still cannot use any action (K84 decision 12). A server (K36) has none of these actions.

**Pause and continue an agent**

5. **A pause ends the programs of the step, with all commands that they started.** The state is `pausing` until Koba
   knows that they ended, and then `paused`. If Koba cannot end them, for example because Rex does not answer, the state
   stays `pausing`, the text says why, and Koba tries again. It never says `paused` while the agent can still work.
6. **An action program is not interrupted,** because nobody could know what it did. The state is `pausing` until it ends. Its
   result counts, and the next step does not start.
7. **`continue` goes on in the same step and the same conversation.** The agent gets the message, or a text that says that a
   pause interrupted its command. Another program of Koba, such as the checks, starts again. A pause is no failure and
   no new try, and its time does not count for the limit of the step.
8. **A paused run has no place,** so the queue starts another ticket. After `continue`, the run waits for a place when there
   is none. The page and the answer say this. `continue` for one ticket also works while the queue is paused. Then
   its next step waits for the queue, if the queue started it.
9. **A paused run keeps its files.** Another ticket that changes the same file still waits
   ([K54](k54-queue-of-tickets.md) decision 8).
10. **A question of a paused run stays,** and a person can answer it. The next step starts only after `continue`. `say`
    does not wake a paused run, and says that `continue` takes the message. `stop` works as before.
11. **A pause stays after a restart and an update of Koba.** A run in the state `pausing` goes on to `paused`.

**Pause all**

12. **`pause_all` pauses the queue first, and then all open runs,** also the ones that a person started. The answer has each run
    with its state. New work that a person starts by hand after this still starts.
13. **`continue_all` starts the queue only when it was on before `pause_all`.** It continues only the runs that `pause_all` paused.
    A run that was paused before, or that is set aside, stays so.

**Set aside**

14. **`set_aside` works for a ticket with an open run, and for a ticket that waits in the queue.** `why` has at most 300
    characters. Koba saves it with the time, the step, and who did it: the page or a program. The page and the reads show
    "Set aside" with these facts.
15. **The run is paused as in decisions 5 to 7.** As soon as its programs ended, Koba looks for the next ticket. The answer says
    so when the queue is paused or stopped, because then no other ticket starts.
16. **It is not a failure, an end, or a leftover.** It does not count for the three failures of K54. Koba does not offer
    its worktree for removal. A ticket that waits "after" this one continues to wait.
17. **It does not hold its files,** because it must not hold the queue. So, before a ticket that is back goes on, Koba looks
    again if another ticket changes the same file. If so, it waits.
18. **`bring_back` puts the ticket at the first place of today.** It starts at its step, with its conversation, when the queue
    is on and has a place. A ticket that had no run goes back without one. `start` and `continue` do not start a
    ticket that is set aside. They name `bring_back`.

**Update**

19. **`update` starts `scripts/local.pl` as a program that goes on without Koba.** This is the program of `mise run local:update`
    ([K51](k51-fast-restart.md)), and [#158](https://github.com/NakamaDevs/koba/issues/158) also uses it. There is no
    second way to update. So the build, the backup, the migrations, and the way back stay the same.
20. **It takes only a release,** such as `v0.33.0`. Without `version`, it is the newest one. It refuses a branch, a
    commit, and a version older than the present one. `mise run local:back` stays the way back.
21. **Work that a restart ends needs `confirm: true`.** Without it, nothing occurs, and the text names this work
    (K51 decision 4). If such work starts during the build, the update without `confirm` changes nothing and says why.
    Agents in Rex go on, and a paused run is not work.
22. **The state is `building`, `changing`, `done`, or `failed`.** It has the version before, the wanted version, and the version
    that works now, which Koba reads from itself. `done` is only for the wanted version. `failed` has the reason. The
    state is a file in the folder of the local Koba, so the new Koba can read it. When the version already works, the
    state is `done`, and nothing restarts.
23. **One update at a time.** A second one gives the state of the first one. A development copy and a Koba without its keeper
    refuse the action, with the reason.

**A step that gave its result**

24. **After a valid result, Koba waits 10 seconds for the commands in the background, and then ends them.** It ends the session
    too, and uses the last valid result. This changes K23 decisions 92 and 113. A turn without a valid result still
    waits for its commands, because their end can bring the result.
25. **From the result to the end, the page and the reads say "The agent gave its result. Koba ends its commands."** They do
    not say that the agent works. Koba ends all processes below the command, first with a request and then without one.

## Limits

- A command that a pause ended can leave a file that is not complete. The text of `continue` tells the agent to look.
- A process that left its command, for example with its own session, can go on. Koba does not find it.
- An old run with one conversation for all steps cannot be paused. `pause` says so, and `pause_all` names it.
- `pause_all` does not pause plans, reviews of the page Tasks, or the update of Koba.
- The answer of `update` comes before the build. When a migration fails, Koba stays stopped (K51 decision 8). Then no page and
  no MCP answers, and only `mise run local:status` and the terminal of the keeper help.
- The first release with `update` still needs `mise run local:update` by hand, because the Koba before it does not know it.
- With `confirm`, the update also ends work that started after the answer.
- A message to an agent that works is [#157](https://github.com/NakamaDevs/koba/issues/157).

## Criteria

```gherkin
Scenario: K87-AC1 The four ways
  When the page, MCP, the API, or the command uses one of the seven actions
  Then the result is the same, and the three programs get the same answer

Scenario: K87-AC2 No wait for a step
  Given a step that does not end, and a Rex that does not answer
  Then each action answers in less than 10 seconds, with a state that a program can read later

Scenario: K87-AC3 Permission
  Given a run with a question that only the page can answer
  Then a program can pause it and set it aside, and cannot continue it or bring it back
  And an agent that Koba started can use no action

Scenario: K87-AC4 Pause during a long command
  Given an agent, headless or in Rex, with a command that works for a long time
  When it is paused
  Then the agent and the command ended after some seconds, and the files and the conversation are there
  And the state was not "paused" before this end

Scenario: K87-AC5 Continue
  When a paused agent continues, with a message or without one
  Then the same step goes on in the same conversation and gets the message
  And the pause is no failure, and its time does not count

Scenario: K87-AC6 The place of a paused run
  Given one place, a run that works, and a ticket that waits
  When the run is paused
  Then the ticket starts, and the run waits for a place after "continue"

Scenario: K87-AC7 An action program
  Given a program that pushes, merges, releases, or deploys
  When the run is paused
  Then the program ends by itself and works one time, and the next step does not start

Scenario: K87-AC8 A question of a paused run
  When a person answers it
  Then Koba keeps the answer, and the next step starts only after "continue"

Scenario: K87-AC9 A restart
  Given a paused run, a run that is pausing, and a ticket that is set aside
  When Koba starts again
  Then none of them works, and each one can go on at its step

Scenario: K87-AC10 Pause all and continue all
  Given the queue is on, one run works, and another run was paused before
  When a program uses pause_all and then continue_all
  Then the queue is on and the first run goes on, and the other run stays paused

Scenario: K87-AC11 A queue that was paused before
  Given the queue was paused before pause_all
  Then continue_all does not start it

Scenario: K87-AC12 Set aside a ticket that works
  When a ticket is set aside with a reason
  Then its worktree stays, the page and the reads show "Set aside" with the reason and the step
  And the next ticket starts, also when it changes the same file

Scenario: K87-AC13 Set aside a ticket that waits
  Then the queue does not start it, and it is not a failure or a leftover

Scenario: K87-AC14 Bring back
  When a ticket that is set aside is brought back
  Then it goes on at its step in its conversation, when there is a place
  And it waits while another ticket changes the same file

Scenario: K87-AC15 Update
  When a program updates Koba to a release
  Then it gets the version before, and later the state "done" with the version that works after
  And the agents in Rex go on, and the paused runs stay paused

Scenario: K87-AC16 An update that would end work
  Given a headless step that a restart ends
  Then an update without confirm changes nothing and names this work

Scenario: K87-AC17 An update that is refused or fails
  Then a branch, a commit, an older version, a development copy, and a missing keeper change nothing
  And a build that fails gives the state "failed" with the reason, and the present version works

Scenario: K87-AC18 One update
  When two programs update at the same time
  Then one update works, and both get its state

Scenario: K87-AC19 A result with a command in the background
  Given an agent that gave a valid result while its command works in the background
  Then the command and its processes ended some seconds later, and Koba uses the result
  And the page and the reads do not say that the agent works

Scenario: K87-AC20 A command without a result
  Given a turn without a valid result, and a command in the background
  Then Koba does not end this command because of decision 24
```

## Proof

The tests have the identifiers in their names. They use synthetic tickets, a false Claude Code, a false Rex, and a folder of
their own for the local version. No test updates the real Koba. The page on a computer and on a phone is in `evidence/k87/`.
One trial with a real Claude Code and synthetic files must show that a conversation goes on after a pause during a command.

## Plan

Each change starts with its tests, and they fail first. Each one leaves all tests of its files green, and is one commit
with `Refs #159`. No program can use an action before change 9, so the rules of permission are there first.

| # | Change | Where | Tests |
|---|---|---|---|
| 0 | **Trial, before the code.** A real Claude Code with the smallest model and an invented file. End its programs during a `sleep` command, then start the conversation again with a message. It must know its earlier words, and give a valid result. If not, stop here and correct decision 7 first | A scratch folder, `evidence/k87/NOTES.md` | By hand |
| 1 | **A step that gave its result.** `claude.pl` keeps the last valid result, writes the line `gave`, waits 10 seconds, and ends the session with all processes below it | `priv/work/claude.pl`, `events.ex`, `outcome.ex` | `step_session_test`: AC19, AC20 |
| 2 | **The state in the database.** The new columns, and the lock that starts no attempt of a paused run | A migration, `run.ex`, `queue_line.ex`, `setting.ex`, `work/pause.ex` (new), `runner.ex`, `flow/parts.ex` | `pause_test` (new): AC8, AC9 |
| 3 | **Pause.** Ends the programs, looks if they ended, and tries again. An action program ends by itself | `pause.ex`, `server.ex`, `runner.ex`, `rex.ex`, `flow/detached.ex`, `flow/engine.ex`, `end.pl` | `pause_test`, `flow/pause_engine_test` (new): AC4, AC7, AC9 |
| 4 | **Continue.** The same attempt and conversation, with the message, when there is a place | `pause.ex`, `server.ex`, `runner.ex`, `queue.ex` | The same two files: AC5, AC6 |
| 5 | **Pause all, continue all** | `pause.ex`, `queue.ex` | `pause_test`: AC10, AC11 |
| 6 | **Set aside, bring back** | `work/aside.ex` (new), `queue.ex`, `work.ex`, `cleanup.ex` | `set_aside_test` (new): AC9, AC12, AC13, AC14 |
| 7 | **The state of an update,** and only a release that is not older | `scripts/local.pl` | `local_test`: AC15, AC16, AC17, AC18 |
| 8 | **Start the update from Koba,** and read its state | `local_update.ex` (new), `release.ex` | `local_update_test` (new): AC15 to AC18 |
| 9 | **The seven actions,** with the rules of permission | `api/actions.ex`, `api/actions/pause.ex` and `update.ex` (new), `api/act.ex`, `bin/koba` | `pause_actions_test` (new): AC1, AC2, AC3. `api_actions_test`: the list |
| 10 | **The page and the reads** | `work_hook.ex`, `agents_live.ex`, the components, `answer.ex`, `board.ex`, `story.ex`, `api/pages/places.ex` | `pause_live_test` (new): AC1, AC12, AC19 |
| 11 | **The texts and the proof** | `README.md`, `docs/local.md`, `CHANGELOG.md`, `evidence/k87/` | A real browser at 1280 and 375 pixels, `mix precommit`, `mise run verify` |

Changes 1 and 7 do not depend on the others. [#157](https://github.com/NakamaDevs/koba/issues/157) also changes
`claude.pl`, and [#158](https://github.com/NakamaDevs/koba/issues/158) also changes `local.pl` and the queue. So look at
`main` before these changes.

**How each part works**

- **The columns.** `work_runs` gets `pause` (nothing, `pausing`, or `paused`), `paused_at`, `pause_by` (`one` or `all`), and
  `pause_text` for the reason of a wait. The present `state` of the run stays as it is. So a question, a step, or a late
  line of an agent cannot remove a pause. `work_queue` gets `aside_at`, `aside_why`, `aside_step`, `aside_by`, and `back`.
  `work_settings` gets `queue_before`. Make the migration with `mix ecto.gen.migration`, then give it the name
  `20261229200000_add_pause_to_work.exs`, because the plan must name each file.
- **No wait.** An action writes its intent in one transaction, in the process that asks. Then it tells `Koba.Work.Server`
  with a cast. It must not use a call, because a call can wait 45 seconds behind a slow Rex. The action looks for the end
  for at most 3 seconds, and then gives `pausing`.
- **The lock.** `Runner.insert` has the lock of the run for each new attempt. There, a pause refuses the attempt. The runner
  also looks before each new turn of the same attempt. In a durable run, a refused turn waits, and is not a failure.
- **The end of the programs.** One worker for each run, started again by the tick of the server:

  | Place | How Koba ends the programs | How it knows the end |
  |---|---|---|
  | Headless | `end.pl` for the process of the attempt and all below it | No process of this list is there |
  | Headless, durable | `Detached.stop/2`, as for "Stop" | The lock of its folder is free |
  | Rex | `Rex.finish/1`, which keeps the tab | Rex says that the program ended |
  | No program, for example a limit of Claude | Ends only the process that waits | |

  The attempt then gets the state `paused`. It is open, so no other attempt starts, but it does not count as work. The
  runner that sees the end of its program looks for the pause first, so it is no failure. A valid result that came
  before the end counts, and then the step is done.
- **An action program** is an attempt of the kind `program` in step 12, 16, or 17. The worker does not touch it.
- **Continue.** A paused attempt of Claude starts with `resume` and the message. The same attempt of a program starts again
  with a new claim. On Rex, the name of the new tab has the number of the start, so Koba cannot take the old tab for it.
  Without a paused attempt, the message goes to the next session, and the runner goes on. A message of a program
  begins with "From the API:". The watch starts at zero seconds without a line, and keeps the seconds of work.
- **The place after continue.** The run waits with `held` as `place`. The check uses the lock and the capacity of the queue,
  also for a run that a person started. It does not look at the pause of the queue.
- **Pause all.** It saves the state of the queue, turns the queue off, and then pauses the runs. A second one does not
  change the saved state. Continue all keeps the time from which the queue counts its failures.
- **Set aside.** A run that a person started gets a line in the queue, because "Bring back" needs one. A line with `aside_at` is not
  in the plan of the queue. Its run does not count in the check of the files.
- **Bring back.** The line is first in today, and `Queue.plan/2` handles it as a ticket that waits. So the cost, the places, and
  the pause apply. Koba looks at the files again. A ticket that is back and still waits does not hold its files. If
  not, two such tickets could wait for each other without an end.
- **The update.** Koba starts `scripts/local.pl` from its own clone, `~/.koba/local/source`, with `detach.pl` and the short list of
  variables of `Koba.Command`. The variables of a release would break the build. `compose.yaml` has a fixed name, so the
  other folder uses the same database. Without `confirm` it uses `--safe`, and with it `--yes`.
- **The state of the update.** `local.pl` writes `update.json` itself, also for `mise run local:update`. Only the process with the lock
  writes it. A new option, `--release`, refuses all that is not a tag `vX.Y.Z` or is older. A new command gives the state as
  JSON, and looks at both locks. If the state says `building`, but no update has the lock, the answer is `failed`.
- **The reads.** `Work.phase/2` gets `pausing`, `paused`, `set_aside`, and `ending`. `koba wait` goes on for `pausing` and `ending`. For
  the other two it ends with status 9, and says why. `koba status` has the update and the runs that are paused.
- **The page.** The ticket has "Pause", "Continue" with its message, "Set aside" with a reason, and "Bring back". The page Agents has
  "Pause all", "Continue all", and "Update Koba". Use the SaladUI button, dialog, input, and alert that are there.

**How the tests work**

- The false Rex waits now for the end of its program. It gets a mode where the program goes on, with a real process number.
  So a test can end a long command there. A file makes it slow or silent, for AC2 and AC4.
- A long command is a script with a child, and the test asks the computer if both processes are gone. The files `hold` say
  when a step ends, so no test waits a fixed time.
- AC7 counts the lines of a false `gh` and the commits on a synthetic server. AC5 compares the ID and the number of the attempts.
- AC9 stops and starts `Koba.Work.Server`, for the runner and for durable steps.
- AC2 measures each action with a slow Rex, while another "Stop" waits for the same Rex.
- `local_test` has false releases and its own folder and port. No test uses `~/.koba` or port 4150.
- Take the check of the pause out of `Runner.insert` for a moment. AC8 must then fail. Write the result in the notes.

**Risks**

- A real conversation can refuse to go on after a pause during a command. Change 0 shows this first.
- The end of Git during a commit can leave a lock file. A test pauses step 8, and the step must work after "Continue".
- An action program can wait for a person for hours. The run then stays `pausing` for this time, and the page says why.
- A pause and the end of a step can come at the same time. A test does both many times: no step is lost or starts two times.
