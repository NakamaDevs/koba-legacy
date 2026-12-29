# K52: Read all that the pages show through MCP, the API, and the command

Issue: [#109](https://github.com/NakamaDevs/koba/issues/109), and the read part of
[#108](https://github.com/NakamaDevs/koba/issues/108). Release: the next one. State: in work.

## Goal

What a page of Koba shows, MCP can read. The owner asks in a conversation, and gets the same answer as on the page.

## Decisions

**One tool**

1. **There is one new tool, `page`.** Its argument `name` selects the page. So MCP has six tools: `status`, `tickets`,
   `ticket`, `questions`, `start`, and `page`. A new page adds a name and not a tool. Without `name`, the answer is the
   list of the pages, with what each one has.
2. **An answer has a summary first, and then the parts of the page.** A part is a list, such as the tickets or the runs.
   The fields are `page`, `now`, `summary`, `parts`, and `more`.
3. **An answer has at most 30,000 bytes.** Each part gets a share, and a part with few items leaves more for the next
   ones. `more` names each part that is not complete: how many items are here, how many there are, and `next`, the input
   for the same tool that gives the next items. A long text is cut, and it says how many characters are not there.
4. **The tools `status`, `tickets`, and `questions` keep the same limit.** A small answer is the answer of the API, as in
   K33 decision 12. A longer one is cut, and `more` says how to read the rest with `page`. The API gives all of it, because
   the command needs it.
5. **The arguments of `page`** are below. An argument that a page does not use is an error, and never ignored.

   | Argument | Use |
   |---|---|
   | `part`, `offset` | One part of the page, from this item. The filters stay |
   | `repository`, `state`, `check` | Filters |
   | `cycle`, `order` | The choice of Home and Tickets (K47): `current` or `all`, and `priority` or `date` |
   | `id`, `run`, `item` | One task, computer, or session, one run of a task, and one piece of work or one project |
   | `number`, `text` | The number of a ticket, and the words to find in the tasks of the repositories |

**The same source**

6. **The page and MCP use the same functions.** What a LiveView calculated by itself moves to `Koba.Board` or
   `Koba.Tasks`, and both use it. The default of a choice is also the same.
7. **A test keeps the rule.** `Koba.Api.Pages` names each page by its address, and for each card of the page the part or
   the field that has it. A test compares this with the router and with the cards in the code of the pages. A new page, a
   new card, or a card without an ID fails the test. What an answer does not have is in `without`, with the reason.

**The tasks and their errors (#108, decisions 1, 2, and 5)**

8. **`tasks`** has the warnings, the queue, the reviews, and the regular reads. **`task`** has one run: its steps, its
   numbers, its pieces of work with the filters `state`, `repository`, and `check`, its projects, the times of the checks,
   and the earlier runs. Without `run`, it is the newest one, as on the page.
9. **`log`** gives the log of one piece of work, in lines. Without `offset`, these are the last lines, because an error is
   there. **`project`** gives the report of one project, and the code and the output of its checks.
10. **`errors` gives findings, not failures.** The failures of one check in one repository, one after the other, are one
    finding, with its first and its last time, its count, and the end of its last log. It is a part of "Tasks" that no page
    has yet. `state` is `open` (the default), `closed`, or `all`.
11. **A finding is closed when the same check passes,** and it then has the run that proves it. When the check fails again,
    this is a new finding. The ID of a finding is that of its first failure, so it stays the same.
12. **The check decides if two failures are the same,** and not the text of the log, because a log has times and numbers.
    For other work, such as a report, the task, the project, and the name decide.
13. **A failure is the smallest piece.** A project that failed because its report failed is not a second finding. A run
    that failed without such a piece is in the part `runs`, with its error.
14. There is no new table: the pieces of all runs are the source. So the findings also have the time before this change.

**Access and text**

15. **The access is that of K29 and K33.** Without the key, nothing answers. `page` only reads, and no action has a new
    right.
16. **Never in an answer:** a key, a token, or a path of this computer (K29, decision 7). Each log, code, and report goes
    through the redaction of Koba (`Checks.clean`) one more time, because an old log can be from an older rule.
17. **The text is data.** The notice of K33 now also names logs, reports, and code.

**The API and the command**

18. **`GET /api/pages`** gives the list, and **`GET /api/pages/NAME`** one page, with the arguments in the query. The
    answers are the same as `data` of the tool. An unknown name or argument gives 400, and an unknown ID 404.
19. **`koba page [NAME]`** has the same arguments as options, and **`koba errors`** is short for `koba page errors`, with a
    text for a person. Both have `--json`.

**The other pages**

20. **The text of a session is not in an answer,** and also not its title, because it has the words of the person.
    `sessions` and `session` give the lists and the numbers. A setting that is off at the start can permit it later.
21. **`models` and `agents`** also have the model and the cost of each step (K50), and the heavy steps that work or wait
    (K46). Home and Tickets have the repositories whose last read failed, and the run of the task has the reason (K53).
22. **`notifications`** has the kept notifications (K49) with their delivery, and which repositories send to Discord. A
    read marks nothing as seen, and no tool can mark one, turn on Discord, or try a delivery again.

23. **`board`** has the board of one `repository` (K44). With `run`, it has the changes of this run. `tasks` names the
    boards in their own part, and `task` does not know them, because their steps have no code.

## Parts

| Part | Pages |
|---|---|
| 1 | Home, Tickets, Tasks, one task with its logs and projects, and the errors |
| 2 | One ticket, Repositories, repository tasks, Plan, Agents, Steps, Models, Notifications, Map, Computers, Sessions, and sign-ins |

## Limits

- The check of a repository that is gone, or that has another name now, stays an open finding. Its last time shows it.
- A run that a person stopped gives no failure and closes no finding.
- The times are in UTC. The answer has `now`, so an application can say what is "today".
- The items can change between two calls with `offset`. Then an item can be there two times, or not at all.
- `agents` does not ask the Rex servers for their state, and `computer` names a folder and not its full path.
- `steps` with a repository reads the files of its default branch from the local clone, as the page does.
- The page shows the full code of a step, and an answer cuts it after 6,000 characters.

## Later

- The queue (#53), and `koba fix`, which makes a ticket from a finding (#108).
- A page that shows the findings.
- The text of a session, with a setting.

## Criteria

```gherkin
Scenario: K52-AC1 Each page has its reads
  When a test compares the router and the cards of the pages with the list of MCP
  Then each page and each card has a part or a field, and each named part exists

Scenario: K52-AC2 Home and Tickets
  Given tickets in and out of the cycle, a question, a ticket with local work, and a closed ticket with a pull request
  Then the tool gives the same tickets in the same order as the page, for each choice of the cycle and the order
  And the numbers of the summary are those of the page

Scenario: K52-AC3 The tasks and one run
  Given a review with projects, checks, a report, and a queue
  Then the tool gives the tasks, the steps, the numbers, the projects, and the checks of the page

Scenario: K52-AC4 The filters of the pieces
  Given a run with 164 pieces of work and 7 failures
  When a client asks for the failed pieces, for one repository, or for one check
  Then it gets exactly these

Scenario: K52-AC5 One finding for the same failure
  Given a check that failed on three days
  Then there is one finding with the first day, the last day, the count 3, and the end of the last log
  When the check passes
  Then the finding is closed and names the run
  When the check fails again
  Then there is a new open finding, and the old one stays closed

Scenario: K52-AC6 A log
  Given a log with a token, a path of this computer, and more lines than an answer can have
  Then the first answer has the last lines, and the calls with "next" give all lines from the first one
  And the token and the path are in no answer

Scenario: K52-AC7 The size of an answer
  Given 100 repositories with 1,000 tickets with long titles
  When a client calls page for Home and Tickets, status, tickets, and questions
  Then each answer has at most 30,000 bytes, and says how to read the rest
  And the calls with "next" give each ticket exactly one time

Scenario: K52-AC8 Two questions of the owner
  Given a question, a ticket that waits, and a check that failed today
  Then the pages home and errors together have all of them

Scenario: K52-AC9 Wrong arguments and access
  When a call has no key, an unknown name, an unknown argument, a wrong value, or an unknown ID
  Then it gets an error without the value, and nothing runs

Scenario: K52-AC10 The API and the command
  Then the API gives the same data as the tool
  And koba errors shows each failure with its log, and koba page shows each page
  And --json gives the answer of the API without a change

Scenario: K52-AC11 The other pages
  Given a ticket with a run, repositories, tasks, plans, agents, heavy steps, costs, computers, and sign-ins
  Then the tool gives the data of each page, and never the hash of a key
  And an unknown ticket, repository, computer, or session is an error

Scenario: K52-AC12 The sessions
  Given a session with a text of the person
  Then the tool gives its numbers and its checkpoints, and not its title and not its text

Scenario: K52-AC13 A failed read and the first view
  Given a repository whose last read failed, and the setting "first_view"
  Then Home and Tickets name this repository, and the first view is that of the page

Scenario: K52-AC14 The notifications
  Given an open notification whose delivery failed, and a done one
  Then the tool gives both states and the error, and each one has the same state after the read
```

## Proof

| Criterion | Level |
|---|---|
| AC1 | Unit: the router, the code of the pages, and the list |
| AC2, AC3 | The page as a LiveView and the tool, with one PostgreSQL |
| AC4 to AC7 | Integration with PostgreSQL |
| AC11 to AC14 | Integration with PostgreSQL, and the page as a LiveView |
| AC8 | Integration, through the address of MCP |
| AC9, AC10 | Requests to the endpoint, and the real command with a real server |
