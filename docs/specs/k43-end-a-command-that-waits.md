# K43: End a command that waits for an input, and go on with the step

Issue: #96. Release: `v0.29.0`. State: done. This spec adds to the watch of
[K23](k23-steps-to-the-end.md).

## Goal

A command of an agent cannot wait for a person. When a command still does nothing for a long time, Koba tells the
owner, ends only this command, and the agent goes on.

## Cause

The shell of an agent has the aliases of the owner, and its input can stay open. So `cp -i` asked "overwrite?", and
a `cat` without a file read its input without an end. Koba saw an open tool, and an open tool can take 60 minutes.

## Decisions

1. **The input of each command is closed.** `start.sh` writes `shell.sh`, and `CLAUDE_ENV_FILE` gives it to Claude
   Code, which runs it before each shell command. It also removes the aliases of `cp`, `mv`, and `ln`. A file that
   the owner already has in `CLAUDE_ENV_FILE` runs first.
2. **The alias of `rm` stays.** With a closed input, `rm -i` removes nothing and ends. It does not wait.
3. **`claude.pl` looks at the commands each 10 seconds.** `shell.sh` writes the number of its process, so Koba never
   takes a server of MCP for a command. A command does nothing when no process of its tree starts, ends, or uses 1
   second of processor time.
4. **Koba tells the owner** when a command does nothing for 5 minutes, or works for 30 minutes. This is one line on
   the page and one notification for each. The text never has the command, because it can have a secret.
5. **Koba ends a command that does nothing for 10 minutes,** with all its processes. The shell ends too, so the rest
   of the command does not run with a missing part. The session goes on, and the agent sees the end of the command.
6. **A command that listens on a TCP port is a server,** and it can do nothing for a long time. Koba does not end it,
   and its silence gives no notification. When `lsof` cannot say this, Koba tells the owner, but ends nothing.
   One look can be wrong on a busy computer. So Koba ends a command only after two looks in a row without a port,
   and after it told the owner.
7. **The sleep of the computer is not work.** One look counts at most 20 seconds.

## Limits

- A command that waits for a service and uses almost no processor time also ends after 10 minutes.
- A command that looks again and again, for example with `sleep` in a loop, is not silent. Koba tells it after 30
  minutes, and the limit of 60 minutes of K23 still applies.
- A program that Koba starts itself keeps the limits of K23.

## Criteria

```gherkin
Scenario: K43-AC1 A command cannot wait for an input
  Given a shell that has an alias of cp, mv, and ln that asks
  When a command of the agent copies over a file, or reads its input
  Then the copy is made without a question, and the read ends at once

Scenario: K43-AC2 The own file of the owner
  Given the owner has a file in CLAUDE_ENV_FILE
  When a command of the agent starts
  Then the lines of this file run too

Scenario: K43-AC3 A command that does nothing
  Given a command of the agent that does nothing
  When the first limit is over
  Then Koba tells it one time
  And after the second limit Koba ends the command and its processes, and the session gives its result

Scenario: K43-AC4 A command that works
  Given a command that uses the processor longer than both limits
  When Koba looks at it
  Then it does not end it

Scenario: K43-AC5 A server
  Given a command that listens on a TCP port and does nothing
  When both limits are over
  Then Koba does not end it, and does not tell it

Scenario: K43-AC6 The owner gets the notification
  Given a line of a slow command
  When Koba reads it
  Then the owner gets one notification without words of the ticket
```

## Proof

The tests are in `test/koba/command_watch_test.exs`, with the identifiers in their names. A trial with a real agent is in
[a comment of #96](https://github.com/NakamaDevs/koba/issues/96#issuecomment-8176643374), with its limits.
