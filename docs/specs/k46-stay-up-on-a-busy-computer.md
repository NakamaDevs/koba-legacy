# K46: Stay up on a busy computer

Issues: #78 and #105. Release: part 1 in `v0.29.0`, part 2 in `v0.30.0`.

- Part 1: a slow database never stops Koba, and something starts Koba again if its process ends.
- Part 2: Koba limits the heavy steps.

## Goal

Koba never ends because the database is slow. If Koba must end, the whole process ends, so that the script or
Docker can start it again. Koba does not start more heavy work than the computer can do.

## Cause

On 2026-12-28 the load of the computer was more than 180, and the database did not answer in time.

1. `Koba.Work.Server` looks at the runs each 3 seconds. The query failed, and this ended the process.
2. The supervisor started it again. `init/1` also asks the database, so the start failed too. A pool that is too
   full refuses a query quickly, so many starts failed in 5 seconds.
3. `Koba.Supervisor` permits 3 starts in 5 seconds. Then it ended, and all pages, hooks, and tasks ended with it.
   `Koba.Tasks.Server` has the same defect: it asks in `init/1` and each 20 seconds.
4. The application was `temporary`, as in each `mix` command. So the Erlang process stayed without port 4150.
5. An error of the database in the process of a step also marked this step as failed.

## Decisions: part 1

1. **An outage is not an error of Koba.** `Koba.Database` knows the errors of a connection: a time-out, a full pool,
   and a server that stops or starts. All other errors stay errors.
2. **Koba waits longer after each try:** 1, 2, 4, 8, 16, and then 30 seconds. The log has one line for each try, without data.
3. **An outage gives no error in the start of `Koba.Work.Server`.** The next message tries the work of the start again,
   and nothing else occurs before it. The process keeps its state in an outage. A click of the owner gets a text that asks for a new try.
4. **The process of a step goes on after the outage.** Before its program starts, the step goes on as after a new start
   of Koba. After the end of the program, the process waits and then saves the result. So no step starts two times.
5. **`Koba.Keeper` holds each part that the pages do not need:** the tasks, the agents, and the readers. When such a part
   ends, Koba starts it again after 1 to 60 seconds, without a limit. It never ends the application.
6. **The page says that the database does not answer,** with the status 503, and loads itself again. It works without
   the database. An open page keeps its content.
7. **The application is `permanent`,** except in tests. If it ends, the Erlang process ends with an error status and writes
   no crash dump, because a dump can have a token.
8. **`scripts/server.sh` starts Koba again** when its status is not 0. It waits 2, 4, 8, 16, and 32 seconds, and stops after
   5 starts. After 10 minutes of work, the count starts again. It does not ask 1Password again. A stop by a person
   (Ctrl+C, or a signal) or the status 0 starts nothing.
9. **A query waits longer for a free connection:** 2 seconds and not 50 milliseconds.

## Decisions: part 2

10. **The heavy steps are 9, 12, 14, and 16.** A correction by Claude has no place, because the program of its step comes
    again and asks for one.
11. **Two heavy steps work at the same time on one computer.** The number is a setting on the page Agents. Each Rex server
    has its own places.
12. **The load is a second gate, only for this computer.** On macOS the load can be high while much of the processor is
    free. So a step waits when the load is above the limit and 80% of the processor is busy. The limit is a setting.
    Without a value it is 6 for each core of the computer.
13. **The database keeps the order,** so a new start of Koba keeps it too. The first run that waits starts first.
14. **One process at a time asks for a place,** with a lock of PostgreSQL in the transaction that starts the step.
15. **Koba looks for a free place each 15 seconds.** The page of the ticket and the page Agents say for what a step waits.
16. **For the API, a run that waits still works.** A program outside needs no new word.

Later: a ticket that goes first when the owner says so, and places for the checks of the reviews (K12).

## Limits

- The tests that Claude starts in its own session have no place. Only the load shows them.
- A step that waits for another person has no place, also when its program looks again.
- A plan that starts in the first seconds after an outage at the start of Koba can get the state "failed". The owner
  can try it again.
- If the database stops between the start of a program in Rex and the note about its tab, Koba waits and then saves it.
  If Koba also ends in this time, it finds the tab by its name, as in K23.
- A review of the tasks that works in an outage can fail. It does not end Koba, and its next time starts a new one.
- Koba on a server does not look each 3 seconds, so it does not show the page of decision 6.

## Criteria

```gherkin
Scenario: K46-AC1 A slow database does not stop Koba
  Given the database gives no answer for many tries
  Then the application stays, with the same process for the agents
  And Koba looks at the runs again when the database is back

Scenario: K46-AC2 A step that ends in an outage
  Given a step works, and the database stops
  When the step ends, and the database comes back
  Then Koba saves the result, and the next step starts one time

Scenario: K46-AC3 A start without the database
  Given the database does not answer when Koba starts
  Then Koba goes on with the open runs when it is back

Scenario: K46-AC4 A part that always fails
  Given a part of Koba ends again and again
  Then the other parts stay, and Koba waits longer between two starts

Scenario: K46-AC5 The page in an outage
  Then the page says that the database does not answer, and loads itself again

Scenario: K46-AC6 The end of the application
  When the application ends
  Then the Erlang process ends with an error status

Scenario: K46-AC7 The script
  Given the process of Koba ended with an error
  Then the script starts it again, at most 5 times
  And a stop by a person starts nothing

Scenario: K46-AC8 More time between two tries
  Then each wait is longer than the last one, up to a limit

Scenario: K46-AC9 Three heavy steps
  Given two places, and three tickets that come to step 9
  Then two work, and one waits and says for what
  And it starts when a place is free

Scenario: K46-AC10 The order
  Given one place, and two tickets that wait
  When Koba starts again
  Then the first one that waited starts first

Scenario: K46-AC11 The load
  Given a load above the limit and a busy processor
  Then a heavy step waits, and it starts when the computer is less busy

Scenario: K46-AC12 The owner and a step that waits
  When the owner stops the run
  Then it does not start later

Scenario: K46-AC13 The page Agents
  Then it shows the heavy steps that work and wait, the load, and the two settings
```

## Proof

The tests have the identifiers. AC1 to AC3 use a second Erlang process with its own database, and a proxy that stops
the connection.
