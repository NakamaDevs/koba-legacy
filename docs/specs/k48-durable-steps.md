# K48: A step goes on when Koba stops

Issue: #100. This spec changes decision 25 of [K23](k23-steps-to-the-end.md) for a run with durable steps.

## Goal

Koba can stop and start at any moment. No step is lost, no step occurs two times, and nobody waits for the
end of the work before a new version.

## What `Jido.Durable` does

`test/koba/flow/jido_durable_test.exs` proves this for jido 3.0.0-beta.3 with PostgreSQL.

| Question | Result |
|---|---|
| What occurs after a killed process? | Nothing goes on by itself. Koba must call `resume` |
| Which parts repeat? | Only the part that did not end. A part that ended does not repeat |
| Does a wait stay? | Yes, with the same ID. A Signal with other data does not end it |
| Two equal Signals? | The next part starts one time, and both calls give the same result |
| A later Signal with another ID? | An error, because the wait is closed |
| Two processes for one Flow? | The second one gets `:execution_busy` at once |
| Timers? | The time is in the database. There is no timer process, so Koba must wake the Flow |
| An external action in an open part? | It repeats. Koba must prevent the second one |

So Jido alone does not keep a program alive. A headless session is a child of Koba, and it ended with Koba.

## Decisions

1. **The program of a headless step has its own session.** `priv/work/detach.pl` keeps it, with its time limit.
   Its folder has a lock, the output, and the exit status.
2. **A new Koba finds the program by its folder,** and waits for its end. When it ended before, Koba reads the
   result. The lock says if it works, so an old process number cannot confuse Koba.
3. **One turn of a run is one durable Flow** with three parts: decide, work, and outcome. Koba saves the attempt
   before its program starts.
4. **A run is a chain of turns, and not one Flow with 20 steps.** Steps go back, and the rules of `Next` say
   where. These rules do not change. The run has the number of its turn, and only one process can take the next.
5. **A wait is a second Flow, `Koba.Flow.Pause`.** Each answer first adds 1 to a count of the run. A run that
   waits compares this count, so an answer between two parts is not lost.
6. **The database of Koba stays the truth** for the page, the API, and the rules. Jido has the state of the turn.
7. **An action of Koba looks first if it is done.** This is so for the push, the pull request, and the release.
   After a stop of the computer it can start again.
8. **A program of a repository in steps 12, 16, and 17 does not start again by itself.** When the computer stopped
   in the middle, Koba asks: "It is done", "Do it again", or "Stop". The recommended answer is "Stop", so
   "Accept all recommendations" repeats nothing. The API cannot answer it.
9. **The setting is `KOBA_DURABLE_STEPS=on`, and it is off at the start.** A run keeps the engine that it
   started with, in `work_runs.engine`. The present runner stays.
10. **On Rex, the turn only opens the tab.** The tab already goes on without Koba.
11. **A program that works takes a place of the agents** after a new start, but its end does not wait for a place.
12. **A heavy step without a place (K46) ends its turn,** and the run waits. The server wakes it when there is a
   place. An outage of the database gives the run a new turn, and the server goes on with it after the outage.
13. **A `Koba.Keeper` holds Jido,** because Jido asks the database at its start. A step that needs Jido before that
   waits, as in an outage.

## Which steps go together

| Steps | Can be one part later | Why not now |
|---|---|---|
| 9, 12, and 14 with their corrections | One Flow with a limit of tries | `Next` has the same limits, and the page shows each try |
| 1, 6, and 8 | One program | Each one can give its step to Claude |

## Limits

- Only runs with steps have this. An agent with one conversation, a plan, and a review task still end with Koba.
- A computer that stops ends the programs too. A session then goes on with its conversation in a new program.
- Koba and its programs must not be in a group that the system ends together. `launchd` ends the process group
  of Koba, and the programs have their own.
- An older Koba does not know a durable run. It would start the open step a second time. End these runs first.
- When Koba stops between the end of a wait for a limit of Claude and the next turn, the step can count one
  failure, and Koba tries it again.
- The states of ended turns stay in the table of Jido.
- Koba on the computer of the owner opens no page until the database answers, because `Koba.Alone` (K51) must
  first know that no other Koba works. The programs of the steps go on in this time. A server has no such wait.

## Later

- A switch on the page for the setting.
- Plans, review tasks, and agents with one conversation.
- Corrections with a limit as one part of a Flow, and fewer lines in the runner.
- Remove the states of old turns.

## Criteria

```gherkin
Scenario: K48-AC1 What Jido does
  Then the tests prove each line of the first table

Scenario: K48-AC2 A step without Koba
  Given a session, a review, or the checks work headless
  When Koba stops, the step ends, and Koba starts
  Then Koba uses this result, and the step started one time

Scenario: K48-AC3 An action occurs one time
  Given a program that acts, or a push
  When Koba or the computer stops in the middle
  Then the action occurred one time

Scenario: K48-AC4 An action that Koba cannot check
  Given the computer stopped in the middle of a program of the repository
  Then Koba asks the owner, and starts nothing

Scenario: K48-AC5 An answer
  Given a run waits for the owner
  When Koba starts again, and two answers come at the same time
  Then one step starts

Scenario: K48-AC6 The present rules
  Then the tests of the present runner pass with durable steps
  And a stop by the owner also ends the program

Scenario: K48-AC7 One notification
  Given a run waits for the owner, or a command of its step is slow
  When Koba stops and starts
  Then the owner gets no second notification for the same stop
```

## Proof

The tests have the identifiers. `KOBA_TEST_DURABLE=1` runs the tests of the runner with durable steps.
[K85](k91-durable-tests.md) runs them in each complete `mise run verify`.
`evidence/k48/` has the stop and the start of a real Koba.
