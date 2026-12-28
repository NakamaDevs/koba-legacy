# K39: Show what the evidence says about each ticket

Issue: none. The owner asked for this on 2026-12-28. Release: the next one. State: in work.

## Goal

Koba uses all the evidence that it already has. No ticket is "unknown" when Git or a pull request shows work, and no
ticket goes away without a sign.

## Cause

1. For `In Progress`, only the text rules gave the state. The step already used Git and the merged pull requests.
2. The step used only merged pull requests. An open one changed nothing.
3. Koba asks Linear only for the projects in `koba.json`, and for the numbers of local work. An open ticket of another
   project, or without a project, was never read, and no page said it.
4. A closed ticket leaves the lists. Its open pull request was then on no page of Koba.
5. Koba did not read the assignee or the priority. A ticket of Linear in two repositories was in "Waiting for you" twice.

## Decisions

1. **The evidence of the step also gives the state.** This is only for a ticket whose text and board give no state. The
   first of these that exists decides: an open pull request, local commits, changed files, the stage of the merged work.
   The table of K1, decision 9, gives the state for the step. The rule has the name `work_evidence`, and the reason of
   the step is its text. Without evidence, the state stays `unknown`.
2. **The board and the text stay stronger.** A status such as `Blocked` or `Todo` keeps its state. A status that Koba does
   not know gives no step and no state, as before.
3. **An open pull request gives the step.** This applies where Git gave it before: `Todo`, `In Progress`, a status that
   names no step, and no status.

   | Open pull requests | Step |
   |---|---|
   | At least one is a draft | 8, Committed on a branch |
   | All are ready for review, also a stuck one | 10, Review |

   A ticket can have more than one part, so the slowest open one decides. A ready pull request is stronger than local
   commits, because these are normally its own commits.
4. **The page says what is good, not only what is wrong.** An open pull request shows "approved" and "checks passed"
   beside its problems, such as "failed check". The reason of the step has the same words.
5. **Tickets with no repository are in one card.** It is on Tickets when no repository is selected, and Home has a line
   with the count and a link. The tickets are in groups, one for each project, and one for "no project". A group with a
   project has the text for `linear_projects` in `koba.json`. Koba does not change the file.
6. **Koba reads these tickets with "Read the tickets",** with one more read of Linear: number, title, address, and
   project. `linear.tickets` counts here too: with `"active"`, only active tickets are in the card. A workspace whose file
   does not use Linear gets no read and no card. An error keeps the last good read, and the card shows its time.
7. **A closed ticket with an open pull request gives a warning,** on Home, on Tickets, and on the page of the ticket. For
   Linear, Koba now also asks for the numbers that open pull requests name, not only for those on this disk.
8. **"Waiting for you" has one line for each ticket,** with all its repositories. The order is:
   1. the tickets of the person whose sign-in Koba uses, and each ticket whose agent waits;
   2. the tickets without an assignee;
   3. the tickets of other persons.

   In each group, the priority decides, and then the date. Each line says whose ticket it is, and its priority.
9. **The tracker says who "you" are.** GitHub has `isViewer` and Linear has `isMe` for each assignee. Koba saves only
   "me", "other", or "nobody", and no name. The page says "another account", because a person can have more than one
   account. This is not a list of people: that is the work of issue #48, and its
   list can replace this rule.
10. **The priority comes from the tracker.** Linear has one. On GitHub, it is the field `Priority` of the board, with the
    names Urgent, High, Medium, and Low, or P0 to P3.

## Limits

- Koba reads the pull requests every 30 minutes, so a step can be this old.
- "Changes requested" stays at step 10. Step 11, Corrections, is still not visible.
- Local commits for a second part, without a pull request, do not hold a ready pull request back.
- A title such as "follow-up of #7" also names ticket 7, as in K10. So a warning can be about an earlier ticket.
- On a server (K36) there is no read of the closed tickets, so the warning of decision 7 is not there.
- When the token belongs to a program and not to a person, no ticket is "assigned to you". The order is then the priority
  and the date, with the tickets of all persons last.
- The words of the states do not change. That is the work of issue #75.

## Criteria

```gherkin
Scenario: K39-AC1 The state from the evidence
  Given a ticket "In Progress" without a text that gives a state
  When it has changed files, commits, an open pull request, or merged work
  Then its state is the one of its step, and the page shows the rule "work_evidence" and the reason
  And without all of these, its state is "unknown"

Scenario: K39-AC2 The text and the board stay stronger
  Given a ticket with an open pull request
  When its newest comment waits for the owner, or its board status is "Blocked"
  Then its state does not change
  And a board status that Koba does not know gives "unknown" and no step

Scenario: K39-AC3 The step from an open pull request
  Given a ticket "In Progress" with local commits
  When its pull request is ready for review
  Then it is at step 10, also with a failed check
  When its pull request is a draft, or a second one is a draft
  Then it is at step 8

Scenario: K39-AC4 Good and bad signs
  Given an open pull request with an approved review and passed checks, and one with a failed check
  Then the list and the page of the ticket show "approved", "checks passed", and "failed check"

Scenario: K39-AC5 Tickets with no repository
  Given open tickets of Linear without a project, and with a project that is not in koba.json
  When Koba reads the tickets
  Then Tickets shows their number, each ticket, the reason, and the text for koba.json
  And Home shows their number
  And a ticket that has a repository through its branch is not there

Scenario: K39-AC6 No Linear, and an error
  Given a file that does not use Linear
  Then there is no read of these tickets and no card
  Given a last good read
  When Linear does not answer
  Then the last tickets stay, with the time of their read

Scenario: K39-AC7 A closed ticket with an open pull request
  Given a closed ticket, and an open pull request that names it
  Then Home, Tickets, and the page of the ticket show a warning with a link to the pull request
  When the pull request is merged, or the ticket opens again
  Then the warning goes away

Scenario: K39-AC8 The order of "Waiting for you"
  Given tickets that wait for a person: mine with priority low and urgent, one of nobody, and one of another person
  Then mine are first, the urgent one before the low one, then the one of nobody, then the one of the other person
  And a ticket whose agent has a question is in the first group

Scenario: K39-AC9 One line for each ticket
  Given a ticket of Linear with work in two repositories
  Then "Waiting for you" has it one time, with both repositories
  And the number in the title counts it one time

Scenario: K39-AC10 The page in a browser
  Given invented data in a real browser, at 1280 and 375 pixels
  Then the cards are readable, and nothing new is wider than the page
```

## Proof

| Criterion | Level |
|---|---|
| AC1 to AC3 | Unit, and a LiveView test |
| AC4, AC7, AC9 | Integration with PostgreSQL, and a LiveView test |
| AC5, AC6 | Unit with a stub server, and a LiveView test |
| AC8 | Unit, with a stub server for each tracker |
| AC10 | A look in a real browser: `evidence/k39/NOTES.md` |
