# K85: Write to an agent while it works

Issue: [#157](https://github.com/NakamaDevs/koba/issues/157). Release: the next one. State: in work.

## Goal

The owner writes to an agent that works: from its tab in Rex, from the page, with the command, the API, or MCP. The agent
reads the message in the same conversation and continues its step. The owner decided this on 2026-12-29. It changes the
decisions 107 and 109 of [K23](k23-steps-to-the-end.md).

## Trial

The trial of the ticket passed, with Claude Code 2.1.358 and its smallest model. [The notes](../../evidence/k85/NOTES.md)
have each case. These facts fix the design:

- With `--input-format stream-json`, a message that comes during a command waits for its end. Then the agent reads it in the
  same turn. Two messages stay two messages. The structured output is correct after them.
- With `--replay-user-messages`, Claude Code gives each message back, with its identifier, when the agent gets it.
- The control request `interrupt` ends the current command at once. A command in the background continues. The turn ends with
  an error, `error_during_execution`, and the next message starts a new turn with a correct result.
- The field `priority: "now"` does not interrupt: the command worked to its end. Koba does not use it.
- A message that comes with the result starts one more turn, and this turn gives a new, complete result.

## Decisions

**The way to the agent**

1. **`claude.pl` keeps the input of Claude Code open during a step,** and writes the prompt and each message there as one line of
   JSON. The other options stay: `--print`, the schema, the settings, and the rules of permission.
2. **A message of Koba is a file in the folder of the attempt, and not keys in the tab.** So the words of the owner in the tab
   cannot mix with a message of Koba. On this computer Koba writes the file. For another computer, Rex copies it. This is
   the same on Rex and headless. Also the texts of Koba itself use this way, for example after a turn without a result.
3. **Each file has one complete message:** its identifier, its number in the order, its author, its text, and "after the
   current command" or "interrupt now". `claude.pl` ignores a file that is not complete, and looks again.
4. **In the tab, each line that the owner types is one message.** A line that starts with `!` interrupts now. The tab says this
   in one line at the start of the step. Keys that the owner typed are never dropped.

**The record and its states**

5. **Koba saves a message before it does anything with it.** The record has the run, the step, the author, the text, the way,
   and the time of each state. A message of the tab comes into the same record through the events of the step.
6. **There are three states,** and Koba goes to the next one only with its proof:

   | The page says | Proof |
   |---|---|
   | Koba has the message | The record is saved |
   | The agent has the message | Claude Code gave the message back with its identifier |
   | The agent answered | The agent wrote a text, or gave its result, after it got the message |

   The page never says "sent". `claude.pl` writes the proof as a line in `events.jsonl`, which Koba already reads on each
   computer. The API and MCP give the same three states.
7. **The history shows the author of each message:** the owner (the page and the tab), a program (the command, the API, and MCP),
   or Koba. A message of a program starts with "From the API:", as in decision 8 of [K84](k84-act-through-mcp.md). It is not
   the yes of the owner. No message of any author changes a rule of permission, answers a question, or permits an action.

**Interrupt now**

8. **"After the current command" is the default.** "Interrupt now" needs a text, because the agent must know what to do next.
9. **An interruption ends what the agent does in the foreground, and not the step.** The session, the files, and the commands in
   the background stay. Koba adds one sentence to the message: the agent must continue the step after it.
10. **The error of an interruption that `claude.pl` asked for is not an error of the step.** It does not count as a try, and it is not
    a turn without a result. Each other error keeps its rule from K23.

**The end of a step**

11. **A message that Claude Code took before the end gets its turn.** The result of the last turn that has a correct result is the
    result of the step. The checks and the handoff do not change.
12. **`claude.pl` closes the input only when it has a result, each message that it gave has its proof, and no command works in the
    background.** After this moment, it takes no message, and it tells Koba which files it did not take.
13. **A message without the proof goes to the next session:** the next try of the step, or the next step that is an agent. The
    page says to which step. When no step comes, the message stays with the text "No agent has this message yet", and
    the owner can start a step with it.
14. **A message is never lost, and in rare cases it comes two times.** When Claude Code ends before the proof, Koba gives the message
    again with the same identifier. After a new start of Koba, the records and `events.jsonl` give the true states.
15. **A message to a step that works is for this step.** A later step gets only what the agent puts into its handoff. "Start this
    step again" with a text stays as it is.

**Where no agent listens**

16. **A step that is a program takes no message.** The page, the command, the API, and MCP say: "This step is a program and takes no
    message." Nothing is saved, and on the page the text stays in its field.
17. **A step that an earlier version of Koba started does not know this way.** Koba says so, and does not save the message. The
    text stays in its field.
18. **`say` without a step now also works for a step that works.** It has one new field, `interrupt`, with the default false. The
    other gates of K31 and K84 stay. An agent that Koba started still cannot use it.

## Limits

- This is for a run with steps. A run with one conversation keeps its rules. In Rex, its tab is the normal terminal of
  Claude Code and already takes words.
- "The agent has the message" does not say that the agent obeys it.
- Only `--print` has the way that this spec uses, and the help of Claude Code does not name the request `interrupt`. A later
  version can change it. Then the message stays with "Koba has the message", and the page shows no false state.
- The trial did not interrupt a subagent, and it used only the smallest model. The trial ran on one computer. The copy of a
  file **to** another computer with Rex is not tested: Koba only copies files from it now. The first piece of work must
  test it. If it fails, the spec needs another way for decision 2.
- The terminal of macOS takes about 1,000 bytes in one line. A longer text belongs on the page. A text with many lines that the
  owner pastes in the tab becomes many messages.
- Koba says that the tab is the owner. Another program of the same user can also type there, as with the key of the API.
- The other parts of [#39](https://github.com/NakamaDevs/koba/issues/39) stay there: the worktree that is gone, and the state
  of a closed ticket.

## Criteria

```gherkin
Scenario: K85-AC1 The same session
  Given a step whose agent runs a command
  When the owner sends a message
  Then the agent gets it after the command, in the same session, and the attempt and the files stay

Scenario: K85-AC2 Each way in
  Then the tab, the page, the command, the API, and MCP each give a message to the step that works

Scenario: K85-AC3 Three states
  When the owner sends a message
  Then the page shows "Koba has the message", and the next state only after its proof
  And no text says "sent" before the agent has the message

Scenario: K85-AC4 Interrupt now
  Given a command in the foreground and one in the background
  When the owner sends a message with "interrupt now"
  Then the first command ends at once, the second one continues, and the agent reads the message in the same session
  And the interruption is not a failed try of the step

Scenario: K85-AC5 The result stays correct
  When a message comes during a step, or together with its result
  Then the step ends with one result that agrees with the schema, and its checks and its handoff are the same as before

Scenario: K85-AC6 Two messages at the same time
  When the page and the tab send a message at the same time, and Koba sends its own text
  Then the agent gets three separate and complete messages

Scenario: K85-AC7 The step ends
  When a message comes after the last moment of a step
  Then the next step that is an agent gets it, and the page names this step

Scenario: K85-AC8 No step comes
  When the run ends with a message that no agent has
  Then the page still shows the message, and says that no agent has it

Scenario: K85-AC9 A new start
  Given messages in each state
  When Koba stops and starts again, or Claude Code ends before the proof
  Then each message has its true state, and each message without the proof goes to the next session

Scenario: K85-AC10 The author
  Then the history shows the owner, a program, or Koba for each message
  And a message of a program starts with "From the API:"

Scenario: K85-AC11 No permission
  When a message says yes to an action that a rule refuses
  Then the rule still refuses it, and an open question stays open

Scenario: K85-AC12 A program
  Given a step that is a program
  Then each way of Koba says that it takes no message, nothing is saved, and the page keeps the text in its field

Scenario: K85-AC13 Another computer
  Given a step on another Rex server
  Then a message, an interruption, and the three states work as on this computer

Scenario: K85-AC14 Headless
  Given a step without Rex
  Then a message and an interruption from the page work as on Rex

Scenario: K85-AC15 A step of an earlier version
  Given a step that an earlier version of Koba started
  Then Koba says that this step takes no message, and saves nothing
```

## Proof

The tests have the identifiers in their names. They use a synthetic Claude Code that writes the lines of the trial. Before the
release, one real session with the smallest model proves AC1, AC4, and AC5 again. One session on a second computer proves
AC13. The result goes into `evidence/k85/`, with pictures of the page at 1280 and 375 pixels.
