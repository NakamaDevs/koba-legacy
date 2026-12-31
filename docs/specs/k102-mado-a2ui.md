# K102: Koba speaks A2UI for the client Mado

Issue: none yet. The owner decided this on 2026-12-31: "Koba are the brains, and A2UI is just the UI."
State: the Koba side is done. The client is the repository Mado (窓, window), and it is not part of this spec.

## Goal

A thin client can be the whole interface of Koba. Koba sends A2UI v1.0 messages on one WebSocket, and the
client draws them and sends back each press. The client has no rule, no key, and no data of its own.
[The contract](../mado.md) has the address, the messages, the catalog, and the actions.

## Decisions

1. **One connection, `/mado/socket`.** It is a WebSocket with JSON texts. `KobaWeb.Mado` checks the access,
   `KobaWeb.MadoSocket` is the process, and `Koba.Mado.Session` has the state and does each press.
2. **The access is the one of the live pages.** On one computer, only a request that comes directly from
   this computer connects, and its `Origin` must be the address of Koba. On a server, `KobaWeb.Guard` asks
   for the session of the owner and the own `Origin`, and a guest does not connect. The connection ends
   with the session. There is no API key, because a page cannot keep one.
3. **The files of the client are at `/mado`,** from `priv/static/mado`. So the client and Koba have the same
   origin. The folder has a placeholder page until the client has a build.
4. **Three surfaces.** `tell` and `timeline` are the two regions of Home, and the client puts them side by
   side on a wide screen. `more` is there only while the owner uses it.
5. **`timeline` uses the functions of the pages.** The questions come from Home, the runs and their steps
   from "Queue & runs", the drafts from Plan, the releases from Releases, and the open notifications from
   Notifications. It shows 50 entries, the newest first, and "Show more" adds 50.
6. **The regions follow Koba.** The process subscribes to the topics of the live pages (the work, the
   notifications, the plans, the tickets, the releases, and the conversations). It also reads every 5
   seconds. It sends a surface only when it changed.
7. **Each request is a conversation in the database,** in `mado_conversations` and `mado_entries`. A
   conversation has, in order: the words of the owner, what Koba proposed, each press, the result of each
   action, each step of its run that started or ended, each question of its run with its answer, and the
   end. The steps and the questions come from the run itself. The owner can write again in a conversation,
   and Koba reads the words with the ticket of that conversation. A conversation is linked to its ticket,
   its run, and its plan. An entry of the timeline for that ticket opens it. `tell` lists the newest 20
   conversations, and the open ones show all their lines.
8. **A conversation ends** when its run ends, when its plan is ready or failed, when an action without a
   ticket is done, after a read, or when the owner closes it. New words open it again.
9. **Rules read the words first, and no model.** `Koba.Mado.Request` knows: start or work on a ticket, stop,
   pause, continue, the status, show a ticket, add a ticket to the queue, start and pause the queue, pause
   and continue all, and an answer to a question that waits. It finds the repository and the ticket from
   the words (`#12`, `APP-7`, "ticket 12"), in English and in Spanish. Two candidates are two buttons. No
   candidate is one short question. Words that name a repository and no ticket are a plan (`plan_start`).
10. **A model reads the other words, with the subscription.** `Koba.Mado.Choose` runs Claude Code without a
    session, as the plans do, with the small model. `Koba.Command` gives the program no variable with a key.
    The model selects one action of the list. `Koba.Mado.Request.checked/1` refuses an action or a field
    that Koba does not have, and a needed field that is missing. Without a model, or after a refusal, the
    conversation says "I did not understand. Here is More.", and More opens with the words in its search.
11. **Nothing that writes runs before "Do it".** A proposal names the exact action and its fields. "Do it"
    runs it. "Change" opens the form of the action in More with the same fields. The status and one ticket
    only read, so they have no proposal.
12. **A press is `Koba.Api.Actions.run/2` or `Koba.Api.Pages.read/1`.** These are the functions of the API,
    of MCP, and of `koba act`, with their checks. So this interface does nothing that those cannot do, and
    a server refuses what it refuses there.
13. **Koba never answers a question about trust or permission.** A question has buttons only when
    `Koba.Work.Permission.answer?/1` permits a program to answer it. Each other question shows its text and
    the address of the page of its ticket. The server checks the question and the answer of each press
    against what Koba has.
14. **A text of a ticket, an agent, a notification, or a model is data.** It is the `text` of a `PlainText`:
    one line, without control characters, without a path of this computer, and with a limit. It is never a
    component, never Markdown, and never a link.
15. **More is generic.** It lists each action by group and each page, with a search. An action has a form
    from its fields. A page is drawn from its data: names with values, headings, and lists that show 10
    items and then "Show more". No page has a screen of its own.
16. **There is no dry mode.** Each press has its real effect.

## Limits

- The conversations are in tables of Ecto, as all data of Koba. The Ash domain of Koba has no data layer on
  purpose (see `Koba.Api`), so a conversation is not an Ash resource.
- A group of actions comes from the name of the action. The list of actions has no group.
- A form has only text fields, because the catalog has no check box and no list. Koba reads `true`, a
  number, and one of the values from the text, and it names the field of a wrong value.
- The model was not run with the real Claude Code. The test uses the false program of the tests.
- A phone app sends no `Origin`, so it cannot connect. It needs its own decision.
- A page that needs a file, a video, or a terminal shows only its data.

## Criteria

```gherkin
Scenario: K102-AC1 Only the owner connects
  Given Koba on one computer
  When a request for /mado/socket has another Origin, no Origin, another host, or a header of a proxy
  Then Koba answers 403
  And on a server, a request without the session of the owner gets 401

Scenario: K102-AC2 The client has the same origin
  When a browser asks for /mado
  Then Koba gives the page of priv/static/mado

Scenario: K102-AC3 Home has two regions
  When a client connects
  Then Koba makes the surfaces tell and timeline
  And each component is of the catalog, and no ID has a hyphen

Scenario: K102-AC4 A text is plain, and the regions follow Koba
  Given a ticket, a question, and a notification with Markdown and HTML
  Then each text is the text of a PlainText
  And a new notification comes to an open client
  And a question that only the page can answer has no button

Scenario: K102-AC5 Words give a proposal
  When the owner writes what to do with a ticket, in English or in Spanish
  Then the conversation has a proposal with the action and its fields
  And the status and one ticket only read

Scenario: K102-AC6 Two candidates, or none
  When two tickets match the words
  Then the conversation has one button for each
  And without a project, Koba asks one short question

Scenario: K102-AC7 New work is a plan
  When the words name a repository and no ticket
  Then the proposal is plan_start for that repository

Scenario: K102-AC8 An answer
  When the owner writes or presses the name of an answer of a question that waits
  Then Koba answers that question, and no other one

Scenario: K102-AC9 A request is a conversation
  Then the database has the words, the proposal, each press, and each result, in their order
  And the conversation shows the steps and the questions of its run, and it ends with the run
  And words in a conversation use its ticket
  And another client shows the same conversation

Scenario: K102-AC10 An action that Koba does not have
  When a client or a model names an action that is not in the list
  Then Koba refuses it, and the conversation says so

Scenario: K102-AC11 Nothing runs before "Do it"
  Given a proposal
  Then the database has no change
  When the owner presses "Do it"
  Then the action runs, and the timeline has its result

Scenario: K102-AC12 More lists all
  Then More has each action and each page, and a search makes the list short

Scenario: K102-AC13 A form from the fields
  When the owner opens an action
  Then each field of the action is a text field
  And "Do it" runs the action, and a wrong value shows the real error

Scenario: K102-AC14 A page from its data
  When the owner opens a page
  Then the surface has its data, without a component that only this page has
```

## Proof

`test/koba_web/mado_test.exs` connects to the real socket of a server on a free port, and each press goes
to the test database. `test/koba/mado/request_test.exs` has the sentences.
