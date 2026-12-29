# K84: Do all that the pages do through MCP, the API, and the command

Issue: [#53](https://github.com/NakamaDevs/koba/issues/53) and
[#119](https://github.com/NakamaDevs/koba/issues/119). Release: the next one. State: in work.

## Goal

What a person can do on a page of Koba, a program can do through MCP, the API, and the command `koba`. The owner decided
this on 2026-12-29. [K52](k52-read-everything-through-mcp.md) did the same for all that a page shows.

## Decisions

**One list of actions**

1. **`Koba.Api.Actions` is one Ash resource, with one line for each action.** Ash has the fields, their types, and their
   limits, and it checks them. MCP, the API, and the command read this resource, and none of them has its own list. A new
   action is one new line. The owner asked for this, to have the least code.
2. **There are three ways to one action,** with the same check and the same answer:

   | Way | The list | An action |
   |---|---|---|
   | MCP | the tool `act` without `name` | the tool `act` with `name` and `fields` |
   | API | `GET /api/actions` | `POST /api/actions/NAME`, with the fields as the body |
   | Command | `koba act` | `koba act NAME [TICKET] [--FIELD VALUE]` |

   MCP has one tool, and not one for each action, because each session of an AI application reads the texts of all tools.
   There is no GraphQL: no program needs it, and it would add packages. The resource can have it later.
3. **A test keeps the rule.** It reads each event in the code of the pages. An event is in an action, in the list of the test for what
   only changes the view, or in the list of what only the page does, with the reason. A new button without a line fails.
4. **Each action calls the function of its button.** There is no second rule. The tool `start` and the addresses of
   [K31](k31-act-from-outside.md) stay as they are.
5. **A wrong field is an error, and never a default value.** The text names the field and what it must be, and not the
   value. A field that the action does not know is also an error. Ash reads the text "7" as the number 7, so the command
   sends its options as they are.

**What stays on the page**

6. **A program cannot give the yes of the owner for the work of an agent.** An agent on this computer can read the key of
   the API, so it could permit its own work. These stay on the page: a question that K31 keeps there, "accept all
   recommendations", a key in a terminal, the trust in a repository, and the permission to push. A program can take the
   permission to push away.
7. **The profiles of the agents, with their accounts and budgets, stay on the page** for the same reason (K52 also does
   not read them).
8. **`say` changes K31 decision 12.** A program can send a message to a run, or send it to a step, when the run has no open
   question and K31 decision 11 permits a new start. The process that sends the message checks this. The message starts
   with "From the API:", so that later sessions do not read it as the words of the owner.

**The queue**

9. **This changes K54 decision 14.** A program can add, move, remove, start, pause, and set the limit of the cost. A ticket
   that is already in the queue stays as it is, and the answer has `added: false`.
10. **A ticket that only the page can start does not come into the queue,** because the queue would start it.

**Actions that leave this computer or that cannot come back**

11. `task_step` with `publish`, `discord` for on, `discord_again`, and `computer_remove` need `confirm: true`. Without it, nothing occurs, and the
    text says what would occur. The page asks the same question.
12. **An agent that Koba started cannot use `act`.** The hook refuses the tool, and the command `koba act`. As in K33
    decision 19, this stops a mistake and not an attack.
13. **On a server,** only the actions work that the page of a server also permits: the notifications, the computers, and
    the read of the tickets.

## Limits

- An answer says that Koba did the action, and not that its work is done. `plan_start` and `task_run` only start.
- A program with the key can now change the settings, the instructions of the steps, and the queue. The key was already
  enough to start an agent.
- `AGENTS.md` says that an agent uses an action on a real Koba only with the yes of the owner.

## Criteria

```gherkin
Scenario: K84-AC1 Each event of a page has its place
  Then each event in the code of the pages is an action, a change of the view, or only on the page with a reason

Scenario: K84-AC2 The queue
  Given a queue that is paused
  When a program adds a ticket, moves it, changes when it is due, and removes it
  Then the queue is the same as after the buttons, and no agent starts

Scenario: K84-AC3 No way around the gate
  Given a run with a question that only the page can answer
  Then a program cannot add its ticket to the queue, and cannot send it a message

Scenario: K84-AC4 The settings
  When a program saves the model of a step, the instructions of a step, the place, and the limits
  Then the pages show them, and the other settings stay

Scenario: K84-AC5 A wrong field
  Then an unknown field, a missing field, and a wrong value change nothing, and the text does not have the value

Scenario: K84-AC6 A confirmation
  Then Discord, the publication, and the removal of a computer do nothing without confirm

Scenario: K84-AC7 The three ways
  Then MCP, the API, and the command give the same list and do the same action

Scenario: K84-AC8 An agent of Koba
  Then its hook refuses the tool act and the command koba act

Scenario: K84-AC9 A server
  Then an action that a server does not permit changes nothing
```

## Proof

The tests have the identifiers in their names. They use synthetic tickets and the PostgreSQL of the tests.
