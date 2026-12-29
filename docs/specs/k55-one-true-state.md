# K55: Show one true state for each ticket

Issues: #112 and all of #39. Release: not decided. State: built, and not released.

## Goal

"Done" means that the complete ticket is done. When something is missing, each place says what. No message to an agent
gets lost, and "Read now" on the page of a ticket gives its new state at once.

## Decisions

**One state**

1. **One function gives the state.** Home, Tickets, the page of the ticket, the API, the command, MCP, the queue, and the
   notifications use it. The first line that is true decides:

   | What is true | State |
   |---|---|
   | The issue is closed, or "Done" on its board, and no run goes on (decisions 3 and 17) | `done` |
   | A question of the run is open | `waiting answer`, as today |
   | The run works, or stopped before its last step | The step of the run, as today |
   | The run ended at its last step, and no criterion is open | `done` |
   | The run ended at its last step, and a criterion is open | `run ended, ticket open`. It waits for the owner |
   | There is no run | The rules of K1 and [K39](k39-correct-ticket-states.md), as today |

2. **A person who closes the issue decides that it is done.** Points that an old run left open are then only in its
   record.
3. **A closed ticket whose run still works shows the run.** The push of a run can close the issue before its release.
4. **`run ended, ticket open` lists each open criterion with its reason,** on the page, in the command, in the API, and in
   MCP. `koba wait` ends then with the new status 11, and not with the status of "done".
5. **A closed ticket shows "done" one time.** It has no error, no "Send", no "Next", and no step of its old run. All of
   this is in the history of the agents.

**The criteria of a ticket**

6. **A program makes the list, and not a model.** Step 1 takes it from the text of the ticket: each point or `Scenario`
   below a heading with the word "Criteria". Without this heading, it takes each box of the text. A box with a check is
   still a criterion, because a check is no proof. When there are none, Triage writes them from the goal.
7. **Triage says for each criterion when a proof is possible:** `now`, `after the release`, or `not possible`, with the
   reason for the last two.
8. **A run covers all criteria of its ticket.** When Triage leaves one out, Koba does Triage one more time and names it.
   When one is still missing, or is `not possible`, Koba asks the owner, and step 3 does not start. The question names each
   criterion and its reason. Its answers are "Check again" and "Stop". No answer makes the scope smaller, and Koba never
   proposes to split the ticket. The owner can change the ticket, and then select "Check again".
9. **Words of the owner to an agent also cannot make the scope smaller.** The list comes from the ticket, so "build only
   part 1" gives the question of decision 8.
10. **Each criterion of the spec names the criteria of the ticket that it covers.** When one has no cover, step 3 does it
    again, with the same limit as in decision 8.
11. **Koba saves the proof of each criterion of the ticket.** For `now`, it is the proof that the check before the push
    accepted (K23, [K42](k42-no-loop.md)). For `after the release`, it is what step 19 saw on the real system. The checks
    before the push and before the release do not ask for this one, and they never count it as proven.
12. **A release alone is not a proof.** While a criterion waits for the released system, the commits say `Refs`, and the
    check before the push refuses a word that closes the ticket, such as `Fixes`.
13. **At the last step, Koba reads the ticket again.** A criterion that is new or has another text is open, with the reason
    "It came after the start". When this read fails, the list of the start counts, and the report says so.
14. **A run without this list is not "done" by its own word.** This is each run from before K55. While its issue is open,
    all criteria of the ticket are open, with the reason "This run has no proof for each criterion", and the page shows the
    text of its step 19. Koba does not guess from the words of a model.
15. **A complete ticket gives no new question.** It shows "done" also while its issue is still open, and says that the
    owner can close it. Koba does not close an issue.

**The end of a run**

16. **When a ticket closes, Koba ends its run that waits or failed,** closes its questions, and keeps its record. The record
    says that the ticket closed. Koba does not stop a program that works.
17. **A run whose own push closed the ticket goes on to its last step,** also when it waits for an answer. Without this,
    nobody could answer a question about its release.
18. **When the ticket opens again, the run stays ended.** The page offers a new start.

**A run without its worktree**

19. **Koba looks for the worktree on the computer of the run** when the page opens, at "Read now", and before each message,
    step, and answer. The look is in the background, and it opens nothing in Rex.
20. **When it is gone, the page says so and has no "Send" and no "Next".** For an open ticket it offers "Start again". This
    ends the old run and starts a new one with a new worktree. The form has the words that the last agent did not get.
21. **When the computer does not answer, Koba does not know it.** The page says this and keeps its buttons. Koba looks again
    before it sends.

**The words of the owner**

22. **Koba saves the words before it does anything else,** with their time and if the agent got them. "What the agent did"
    shows them. This is for runs with steps and for runs with one conversation.
23. **"Sent to the agent" shows only after the agent has the words.** This is the event of Claude Code that it took a
    message, or the start of the session that has the words in its prompt. Until then, the page says "Saved. The agent does
    not have it yet".
24. **When the agent does not get them, only the error shows,** and the words are in the text field again, also after a
    reload of the page.
25. **A start that fails leaves no empty Rex session.** Koba closes only the session or the tab that this start opened. The
    text of its error is on the page. This changes the rule that a pane with an error stays, but only for a start.

**Read now**

26. **The page of a ticket has "Read now" and the time of its last read.** It reads this one issue from GitHub or Linear,
    open or closed, and its worktree. It reads no other repository.
27. **Koba also does this in the background when the page opens,** if the last read is older than 1 minute.
28. **One ticket has at most one read in 10 seconds.** A press before that says when the next one is possible.
29. **A failed read changes no state.** The page says why, with the words of [K53](k53-say-why-a-read-failed.md).
30. **The newer read wins.** A read of all tickets that started before "Read now" does not bring back the old state.
31. **A ticket that Koba does not know can be read by its address,** when Koba knows its repository. The page of this address
    and `koba start` do this by themselves. A number of a pull request gives a text, and no ticket.
32. **The command, the API, and MCP can do the same:** `koba show TICKET --now`, `now=true` for the address of one ticket,
    and `now` for the tool `ticket`. So MCP keeps its six tools. This changes decision 8 of
    [K33](k33-use-koba-through-mcp.md), which had no read "now". It writes nothing to GitHub or Linear.

**The queue and the notifications**

33. **A run with the end `run ended, ticket open` frees its place and its files,** and it is not a failure. A line "After #N"
    waits until #N is "done", and says why. This changes decision 7 of [K54](k54-queue-of-tickets.md).
34. **The notification says "All steps ended. The ticket is still open",** with the number of open criteria. It has no words
    of the ticket.

## Limits

- Koba cannot know if the text of a ticket has a requirement outside its criteria. Triage names such a point.
- A list has at most 40 criteria. With more, Koba asks as in decision 8.
- A page that stays open does not read by itself. The task for all tickets still reads every 30 minutes.
- A proof of step 19 is what an agent saw. The page names it so. The proof of an `owner` criterion is only the answer of the owner.
- A server ([K36](k36-sign-in-to-the-server.md)) starts no work, so it has no "Start again".

## Criteria

AC1 to AC13 have the order of the criteria of #112. AC14 to AC16 are the criteria of #39.

```gherkin
Scenario: K55-AC1 The last step with an open criterion
  Given an open issue, and a run that reached step 20 with an open criterion
  Then Home, Tickets, the page, the command, the API, and MCP show "run ended, ticket open", and none shows "done"

Scenario: K55-AC2 What is open
  Then the page, the command, and MCP list each open criterion of this ticket with its reason

Scenario: K55-AC3 A scope that is too small
  When Triage leaves out a criterion two times, or says that one is not possible
  Then step 3 does not start, no file changes, and the page names each missing criterion and its reason

Scenario: K55-AC4 A complete ticket
  Given a run at its last step, with a proof for each criterion
  Then the ticket shows "done", and Koba asked no new question

Scenario: K55-AC5 The stored result of #58
  Given the stored attempts of the run of #58, and its issue still open
  Then the state is "run ended, ticket open", with the criteria and the text of step 19
  And after the issue closes, the state is "done"

Scenario: K55-AC6 The stored result of #38
  Given the stored run of #38 that failed at step 11, and its closed issue
  Then the page shows "done" one time, and no error, no "Send", and no "Next"
  And the old error is in the history

Scenario: K55-AC7 No worktree
  Given an open ticket whose run has no worktree
  Then the page says so and offers "Start again", without "Send" and "Next"
  And Koba opens no tab in Rex before the owner starts it

Scenario: K55-AC8 A start that fails
  Then the page shows the error, and never "Sent to the agent"
  And Rex has no session or tab of this start, and the other tabs of the ticket stay

Scenario: K55-AC9 A sentence about a feature
  Given a ticket without an agent, with the text of #38
  Then its page, Home, and Tickets do not show "waiting answer"

Scenario: K55-AC10 The Koba of the owner, after the release
  Then the pages of #38, #58, #76, and of each other run without a worktree are correct

Scenario: K55-AC11 Read now
  Given an issue that closed on GitHub after the last read
  When the owner presses "Read now" on its page one time
  Then it shows "done", and Koba read no other repository
  And an issue that opened again is open again after one press

Scenario: K55-AC12 The time and the error of a read
  Then the page shows the time of the last read of this ticket
  And after a failed read the old state stays, and the page says why the read failed

Scenario: K55-AC13 A ticket that Koba does not know
  When a person opens its address, or uses "koba start"
  Then Koba reads this ticket, and the page and the start work at once

Scenario: K55-AC14 A message that cannot start an agent
  Then the words are in the text field and in "What the agent did", also after a reload

Scenario: K55-AC15 "Sent to the agent"
  Then this text shows only after the agent has the message

Scenario: K55-AC16 Closed on GitHub
  When the owner opens the page of a ticket that closed after the last read
  Then it shows "done" without a press and without a wait of 30 minutes

Scenario: K55-AC17 Words that make the scope smaller
  Given a start with the words "Build only part 1"
  Then the criteria of the ticket stay the same, and AC3 is true for the ones that Triage leaves out

Scenario: K55-AC18 A criterion for the released system
  Then the push and the release do not wait for it, and a commit with "Fixes" is refused
  And without a proof from step 19 the ticket stays open after the release

Scenario: K55-AC19 A ticket closes during its run
  Then a run that waits or failed ends, and its record stays
  And a program that works goes on, and a run whose own push closed the ticket does its last steps

Scenario: K55-AC20 Two reads at the same time
  Then a read of all tickets that started before "Read now" does not bring back the old state

Scenario: K55-AC21 A criterion that came later
  When a new criterion is in the ticket at the last step
  Then the ticket is not "done", and the page names the new criterion

Scenario: K55-AC22 The queue and the notification
  Given a run that ended with an open criterion
  Then a line after this ticket waits, the place is free, and the notification does not say "done"

Scenario: K55-AC23 Read now from outside
  Then the command, the API, and MCP read one ticket now, and MCP still has six tools
```

## Proof

- The tests have the identifiers in their names. The test for AC5 has the stored data of #58, and the one for AC6 has the
  stored data of #38. Both have no path of a computer and no private name.
- The tests for AC7, AC8, and AC15 use the real answers of Rex, saved from the real program. Invented answers hid a defect
  in #76. When a real answer is not available, the notes say so.
- The pages are in a real browser, on a wide and on a narrow page, in `evidence/k55/`.
- **Only the Koba of the owner can prove AC10, after the release.** Until then #112 is not done and stays open. So the
  commits say only `Refs #112`. The gate refuses a commit with `Refs` and another ticket, so a commit names #39 only in
  a sentence. Both issues close together after this look.
