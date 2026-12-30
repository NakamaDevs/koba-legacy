# K54: Work through a queue of tickets

Issue: #53. Release: not decided.
Changed by [K55](k90-one-true-state.md): a line that waits for another ticket waits until this ticket is really done, and not only until its steps
ended.

## Goal

The owner puts tickets in an order. Koba works through them, and says for each one why it waits.

## Decisions

1. **One queue for all repositories, in the database.** So a new start of Koba keeps the order. Each ticket has at most
   one open line in it. [K86](k86-release-in-the-queue.md) adds a line for a release, without a ticket.
2. **Each line is for today, for this week, or for later.** Koba takes the lines for today first, and then the ones for
   this week. It never starts a line for later. "Next" puts a line first, for today.
3. **The owner starts and pauses the queue.** A new queue is paused, and it adds and moves tickets also then.
4. **In a pause, the open step ends, and the next one does not start.** No work is lost. After the pause, the ticket goes
   on with this step. This is only for tickets that the queue started.
5. **The free resources of the computer decide how many tickets work** ([K61](k61-adaptive-capacity.md)). There is no
   limit for a repository, because each ticket has its own worktree. An agent mostly waits for its model, so the free
   processors do not limit the agents. Low memory, a full disk, and a saturated processor stop new starts. A number that
   the owner saves is a maximum, and the safety ceiling is 20. The owner decided this on 2026-12-29. Agents that the
   owner started by hand count too. A ticket that waits for a person has no place. A started ticket that waits for the
   computer keeps its place in the queue. The heavy steps keep their own places
   ([K46](k46-stay-up-on-a-busy-computer.md)).
6. **After an answer, a ticket goes on at once.** Then there can be one more than the places for some time, and nothing new
   starts.
7. **"After #N"** waits until the run of #N did all its steps, with the release, or until #N is closed. It is a ticket of
   the same repository. Koba refuses a circle.
8. **Two tickets of one repository work together when they share only lists of entries** (#154, #188). A ticket
   knows its files from the plans of its steps 3 and 5. So Koba holds it before step 6 when another ticket that
   changes its files now names the same code file, and the page names the file. The rule for a file that does not hold
   comes from the Git attributes of the repository: `merge=union` for a list of entries, and `-koba-hold` for a file
   that the integration joins, such as `mix.exs`. The ticket goes on when the other one is done, stops, or is paused.
9. **The queue starts nothing** in a pause, after three failures one after the other, at the limit of the cost for the
   day, and while Claude has a usage limit. Tickets that work go on, except in a pause. After three failures only the
   owner starts the queue again. A failure is an error, or the question after the last try of K23.
10. **The limit of the cost has no value at first.** The cost is the price of the API for the steps that started today, in
    the time zone of the computer. The page always shows it.
11. **One process starts the tickets.** It saves the identifier of a run before the run starts. So a new start of Koba
    finds what it did, and starts no ticket two times.
12. **A ticket that cannot start has a text,** such as "This ticket is closed". The queue goes on with the others. "Try
    again" removes the text.
13. **When the owner starts a ticket of the queue by hand,** the line shows this run, and a pause does not stop it.
14. **MCP, the API, and `koba page agents` read the queue** (K52): its state, the cost of the day, and each line with the
    same text as on the page. [K84](k84-act-through-mcp.md) also lets them change it.
15. **A stop by the owner ends the line.** The queue does not start this ticket again.
16. **With durable steps (K48), a held step ends its turn,** as a heavy step without a place. A step that ends while Koba
    is off counts, and the pause holds the next one after the new start.

Later: the mouse, hours of work, an estimate if
all fits, the report of the day and of the week, and a proposal for a ticket without a clear goal.

## Limits

- A file that no plan names can still give a conflict. Then K23 takes the newest base.
- The plans for new tickets (K18) are not in the cost of the day.
- A server (K36) has no queue, because it starts no work.

## Criteria

```gherkin
Scenario: K54-AC1 A question does not stop the queue
  Given three tickets in the queue
  When the second one asks a question
  Then the first and the third one end without an action of the owner

Scenario: K54-AC2 A new start of Koba
  Then the queue goes on in the same order, and starts no ticket two times

Scenario: K54-AC3 The same file
  Given two tickets whose plans name the same code file
  Then the second one waits before step 6, and the page names the file
  Given two tickets whose plans share only files with `merge=union` or `-koba-hold`
  Then both work at the same time, each in its worktree

Scenario: K54-AC4 The limit of the cost
  When the cost of the day is at the limit
  Then no new ticket starts

Scenario: K54-AC5 The order and the places
  Then as many tickets work as this computer has places, also of one repository, today before this week, and never a line for later

Scenario: K54-AC6 A pause
  When the owner pauses the queue
  Then the open step ends, and the next one starts only after the pause
  And a ticket that the owner started by hand goes on

Scenario: K54-AC7 Three failures
  When three tickets fail one after the other
  Then the queue stops, and only the owner starts it again

Scenario: K54-AC8 After another ticket
  Then a line waits until the other ticket is done, and a circle is refused

Scenario: K54-AC9 A usage limit of Claude
  Then no new ticket starts until the limit ends

Scenario: K54-AC10 A ticket that cannot start
  Then its line says why, and the next one starts

Scenario: K54-AC11 The page
  Then the owner adds, moves, and removes a ticket with the keyboard, starts and pauses the queue
  And each line says why it waits

Scenario: K54-AC12 MCP
  Then the page `agents` of MCP has the same lines, texts, and cost as the page of Koba
```

## Proof

The tests have the identifiers in their names. They use a false `claude`. The page is in `evidence/k54/`.
