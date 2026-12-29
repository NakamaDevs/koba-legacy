# K45: See what Jido does, with Jido Studio

Issue: [#99](https://github.com/NakamaDevs/koba/issues/99). Release: `v0.32.0`. State: in work.

## Goal

The owner opens a page in the Koba of this computer. It shows each Jido agent, its state, its last turns, and why a
turn failed. Before, only the log had this.

## Words

- An **agent** is the Jido process of one ticket. Its name is the repository and the number, for example
  `example/repo#7`.
- A **turn** is one work of an agent. In Koba, a turn saves one ticket.
- **Studio** is [Jido Studio](https://github.com/agentjido/jido_studio), a set of pages of the Jido project.
- The **local Koba** runs on the computer of the owner. The **server** is Koba in the server mode of
  [K36](k36-sign-in-to-the-server.md).

## What Studio does not do

Studio shows that a turn failed, but not why. Jido gives Studio no reason. Studio also has no metrics, and it cannot show
an agent that did not start. So Koba has a small page of its own for these three things.

## Decisions

1. **Koba uses Jido Studio,** and not `jido_live_dashboard`, which needs Jido 2.
2. **`mix.exs` pins the commit `63e2effd11ca226f0e01eddfcb90d909efab6d01`.** It is a part of `main`, and it came on
   2026-12-13. It has the agent list, the state, and the turns. The newest commits are from 2026-12-28, and a package
   must be at least 7 days old. Read the code of this commit in `lib/`, `priv/`, and `mix.exs` before use. If it does not
   work with the packages of Koba, take `e92a34e` from 2026-12-24, but not before 2026-12-31.
3. **Studio is in each build for your own computer:** the build for development, the build for tests, and the release of
   the kind `local`, which the owner uses each day since [K51](k51-fast-restart.md). A build for production is always a
   server, so it does not have the package.
4. **Studio is at `/studio`, and it is read-only.** Koba gives it no right to act, no button that sends a signal, and no
   page of components.
5. **A new page, `/jido`, is the way in.** The top menu gets the link "Jido". The page has the link "Open Jido Studio",
   the failures, and the metrics. A link to Studio loads the full page, because the scripts of Studio need this.
6. **Both pages have the access check of the normal pages,** such as `/tickets`. They show no more than these pages: the
   name of a repository and the number of a ticket. The stricter check of the agent sessions is not necessary.
7. **On the server, both addresses have the status 404 for the owner,** and the menu has no link. A visitor without a
   session gets the same answer as for each other address. This is also true for a build that has Studio.
8. **Koba keeps each failed save of a ticket,** at the one place that starts the turns. This includes an agent that did not
   start, and an agent that did not answer. The caller gets the same answer or the same exit as before.
9. **A failure has a time, the agent, a reason, and the turn if there is one.** The link of the turn opens it in Studio. The
   reason is a sentence of Koba, with the error type and the error code of Jido:

   | Case | Text |
   |---|---|
   | The agent did not start | `Koba could not start the agent of this ticket.` |
   | Jido refused the data | `Jido refused the data of the ticket.` |
   | The database gave an error | `The database did not accept the save.` |
   | No answer after the full wait of Koba | `The agent did not answer in 40 seconds.` |
   | No answer after a shorter limit of Jido, for example 5 seconds to find the agent | `The agent did not answer in time.` |
   | Another case | `The turn failed for another reason. The log has the error.` |

10. **Koba never shows the message of an error,** because it can have the text of a ticket or a value of the database.
    The type and the code are fixed names of Jido.
11. **Koba collects the events of `Jido.Telemetry.metrics/0` itself,** in memory. The list only describes metrics, and
    nothing in Koba collects them now. The page shows for turns and for saves: the number, the failures, the average time,
    and the longest time, since the start of Koba.
12. **A conflict is not a failure of a save.** Koba asks Jido to create the agent before each save. For an agent that is
    there, Jido answers with a conflict. The page counts it separately, as "Already there".
13. **An idle agent stays for 1 hour in the local Koba,** and not 5 minutes. Koba reads the tickets every 30 minutes, so an
    agent stays longer than one read. The page `/jido` says the limit and takes it from the setting. The server keeps
    5 minutes.
14. **The page `/jido` updates by itself.** It keeps the newest 100 failures.
15. **MCP, the API, and `koba page jido` read the same data as `/jido`,** as
    [K52](k52-read-everything-through-mcp.md) asks for each page of Koba. The pages of Studio are not a part of this,
    because their code and their data come from the package.

## Limits

- Koba saves only a new or changed ticket. The agent of a ticket without a change does not start, so it is not in Studio.
- The failures, the metrics, and the turns are only in memory. They are empty after a restart of Koba.
- Studio shows at most 50 turns of an agent, and only since its last start. After the agent stops, the link of a failure
  opens a page without the turn. The reason stays on `/jido`.
- When an agent does not answer in time, its turn can still end well later. Studio then shows a good turn, and `/jido` shows
  that the answer was late.
- Koba knows the reason only for the turns that it starts itself. Nothing else starts a turn now.
- Studio has its own look, its own theme button, and no link back to Koba.
- An open page of Studio shows new agents and new turns only after "Refresh".
- Studio is not on Hex, and its authors do not recommend it for production. A new commit needs a new look at its code.
- The server gets no page and no metrics of Jido. This needs a later ticket.

## Criteria

```gherkin
Scenario: K45-AC1 The agent of a ticket
  Given the local Koba, and a new ticket that Koba has just read
  When the owner opens /studio/agents
  Then the list has the agent of this ticket
  And the page of the agent shows its state, and its turns show one good turn

Scenario: K45-AC2 A failed turn
  Given a turn of an agent that failed
  Then Studio shows this turn as failed
  And /jido shows the agent, the time, the reason, and a link to this turn in Studio

Scenario: K45-AC3 Each kind of failure
  Given an agent that did not start, data that Jido refused, an error of the database, and an agent without an answer
  Then /jido shows the text of decision 9 for each one
  And the caller of the save gets the same answer or the same exit as before

Scenario: K45-AC4 No private text
  Given a failure whose error has the title of a ticket, a password, and an address of a database
  Then none of the three is on /jido or on a page of Studio

Scenario: K45-AC5 Read-only
  Given the page of an agent in Studio
  Then it has no button that sends a signal, and Studio refuses the event of such a button
  And /studio/components has the status 404

Scenario: K45-AC6 The server
  Given the server mode
  When the owner with a session asks for /jido, /studio, /studio/agents, or a page below them
  Then the answer has the status 404, and the menu has no link to them
  And without a session, the answer is the same as for /tickets

Scenario: K45-AC7 The builds
  Then the packages for production do not have jido_studio, and the release for production does not have its files
  And the release of the kind local has jido_studio, and it starts with /jido and /studio
  And both images of the server still build and start

Scenario: K45-AC8 The way in
  Given the local Koba
  Then the menu has the link "Jido", and /jido has the link "Open Jido Studio"
  And /jido and /studio have the same answer as /tickets for each kind of visitor of K17

Scenario: K45-AC9 The metrics
  Given two good turns and one failed turn
  Then /jido shows 3 turns, 1 failure, the average time, and the longest time
  And the saves have their own number, failures, and times

Scenario: K45-AC10 A conflict
  Given a ticket whose agent is there
  When Koba saves the ticket again
  Then "Already there" goes up by one, and the failures of the saves stay the same

Scenario: K45-AC11 An idle agent
  Then the local Koba keeps an idle agent for 1 hour, and the server for 5 minutes
  And /jido says the limit that the setting has

Scenario: K45-AC12 The exact package
  Then mix.exs and mix.lock have the full commit of decision 2, and Jido stays 3.0.0-beta.3
  And the evidence has the date of the commit and what a person or an agent found in its code

Scenario: K45-AC13 The list of the failures
  Given 101 failures
  Then /jido shows the newest 100, with the newest first
  And a new failure comes to an open page without a reload

Scenario: K45-AC14 The pages in a browser
  Given a real browser at 1280 and 375 pixels, with invented tickets
  Then /jido, the agents, the page of an agent, and a failed turn are readable
  And the evidence has a picture of each one
```

## Proof

The tests have the identifiers in their names. `mise run verify` runs them. `mise run verify:server` proves the part
of K45-AC7 about the real images. `evidence/k45/NOTES.md` has the build and the start of the release of the kind `local`
for K45-AC7, the look at the code of Studio for K45-AC12, and the pictures for K45-AC14. The pictures use their own database, home folder, and port, and no real ticket.
