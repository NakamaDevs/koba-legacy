# K47: Show the current cycle first, by priority and date

Issue: [#92](https://github.com/NakamaDevs/koba/issues/92). Release: the next one. State: in work.

## Goal

The owner opens Koba and sees the status of all projects: the work of the current cycle, in the order of priority and
date. All other open tickets are one click away.

## Decisions

1. **One concept, "cycle", for each tracker.** Koba keeps for each ticket the source of the cycle, its name, its start,
   its end, and if the ticket is in the current one.
2. **Linear: the current cycle of the team** (`activeCycle`). A team without one, for example between two cycles, has no
   source.
3. **GitHub: the first source that the board of the ticket has.**
   1. A field of the type Iteration that has an iteration for today.
   2. The column `Status`. `Todo` and each later open column are in the cycle. `Backlog`, `Needs spec`, `Done`, and each
      column before `Todo` are not. When there is an Iteration field without an iteration for today, the page says so.

   A milestone is not a cycle. When a ticket is not on a board, and other tickets of its repository are, it is not in
   the cycle.
4. **No source: Koba shows all tickets of this tracker,** and the page gives the reason. This applies to each repository
   on GitHub and to each team in Linear. A read from before this change also has no source.
5. **The filter "Current cycle"** is on Home and on Tickets, and it is on by default. "All open" shows the rest. The URL
   has the choice: `cycle=current` or `cycle=all`. It works together with `repos`.
6. **Nothing important disappears.** These tickets stay on both pages, also outside the cycle: a ticket that waits for an
   answer of the owner, and a ticket that has an agent. The filter says how many tickets it hides.
7. **Each row says if the ticket is in the current cycle.** If not, it says why the ticket is there: an answer, an agent,
   local work, or started.
8. **The order:** the priority, then the nearest date, then the newest change. A ticket without a priority or a date is
   after the ones that have it. `order=date` in the URL puts the date first. Tickets that are done are last.
9. **"Waiting for you" keeps its groups of K39:** yours, nobody's, and other persons'. In each group, the order of
   decision 8 applies, but the longest wait is before the newest change.
10. **The date** is `dueDate` in Linear. On GitHub it is the field `Target Date` of the board (or `Due Date`, `Due`,
    `Deadline`, `End Date`), and then the date of the milestone.
11. **Home has one line for each project,** which is a repository: its cycle with the dates, the number of its tickets by
    state, and what waits for the owner. The line also counts what waits outside the cycle. The projects with no started
    work and no cycle are in one closed list.
12. Koba only reads. It changes no cycle, date, or priority.

## Limits

- Koba reads only open tickets, so the numbers do not have the finished tickets of the cycle.
- With `"linear": {"tickets": "active"}` (K8), "All open" has only the cycle, the started tickets, and local work.
- A ticket on more than one GitHub board uses the first board.
- The filter shows the cycle of the last read, which can be 30 minutes old.

## Later

- `koba.json` can change the default of the filter.
- The number of tickets of the cycle that have no repository.
- A notice on the page when a tracker does not answer. Until then, the last good tickets stay, with the time of their
  read, so there is no empty cycle.

## Criteria

```gherkin
Scenario: K47-AC1 The current cycle of Linear
  Given a team with a current cycle, one ticket in it, and one ticket out of it
  When Koba reads Linear
  Then each ticket has the name and the dates of the cycle, and only the first one is in it
  And a ticket of a team without a current cycle has no source, with the reason

Scenario: K47-AC2 The source on GitHub
  Given a board with an Iteration field that has an iteration for today
  Then this iteration is the cycle
  Given a board without one
  Then Todo and the later columns are the cycle, and Backlog and Needs spec are not
  And the page says which source it uses

Scenario: K47-AC3 The filter on Tickets
  Given tickets in and out of the cycle
  Then Tickets shows only the ones in the cycle, and says how many it hides
  When the owner selects "All open"
  Then the other tickets are there too, and a new load of the address keeps the choice and the repositories

Scenario: K47-AC4 No source for a cycle
  Given a repository without a board
  Then all its tickets are there, with the reason

Scenario: K47-AC5 Nothing important disappears
  Given a ticket out of the cycle that waits for an answer of the owner
  Then it is on Home, and its row says why

Scenario: K47-AC6 The order
  Given two tickets with the same priority and different dates
  Then the nearest date is first, and a ticket without a priority is last
  When the owner selects "Date first"
  Then the nearest date is first for all priorities

Scenario: K47-AC7 One line for each project
  Given projects with a cycle and without one
  Then Home has a line for each one, with its cycle, its tickets by state, and the number that waits for the owner

Scenario: K47-AC8 The page in a browser
  Given invented data in a real browser, at 1280 and 375 pixels
  Then the filter and the order work with the keyboard, and nothing new is wider than the page
```

## Proof

| Criterion | Level |
|---|---|
| AC1, AC2 | Unit with a stub server. The queries also ran against the public schemas |
| AC3 to AC5, AC7 | LiveView test with PostgreSQL |
| AC6 | Unit, and a LiveView test |
| AC8 | A look in a real browser: `evidence/k47/NOTES.md` |
