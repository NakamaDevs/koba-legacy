# K29: Use Koba from an API, a command, and MCP

Issue: #43. Release: `v0.23.0` for part 1. State: part 1 is released. Part 2 is #62, with its own
spec [K31](k31-act-from-outside.md). Part 3 is #63, with its own spec
[K33](k33-use-koba-through-mcp.md).

## Goal

A person in a terminal, a script, or an AI application sees the state of Koba without the pages. They use one
API with one set of rules, and it gives the same state as the pages.

## Parts

Each part has its own run and its own release.

| Part | What it gives | State |
|---|---|---|
| 1. Read | The API for the status, the tickets, one ticket, and the open questions. The commands `koba status` and `koba show` | This spec, `v0.23.0` |
| 2. Act | `koba start`, `koba wait`, `koba stop`, and `koba answer` | [K31](k31-act-from-outside.md), `v0.24.0` |
| 3. MCP | The read actions and `start`, with `ash_ai` | [K33](k33-use-koba-through-mcp.md), `v0.25.0` |

All decisions and criteria below are for part 1, if they do not name another part.

## Decisions

**Base**

1. **Ash is a layer above the functions that Koba has.** One Ash domain has the actions, and each action calls
   the same functions as the pages. No module and no table moves to Ash, and no page uses the domain.
2. **The versions are `ash == 3.42.1` and `ash_json_api == 1.8.0`.** They are the newest suitable versions that
   are at least 7 days old on 2026-12-26. A test in step 2 proved that they work with
   `jido == 3.0.0-beta.3`, Phoenix, and Ecto. `ash_ai` comes in part 3. Koba does not use `ash_jido` or
   `ash_authentication`.
3. **The domain uses only a small part of Ash,** because these versions have known security advisories. It has
   only actions that Koba wrote and that give a map. It has no data layer, no policy, no private attribute, no
   route for a relationship, and no filter, sort, or selection of fields from the request.

**What the API gives**

4. **There are four addresses, and each one only reads.** Each answer is JSON.
   [K31](k31-act-from-outside.md) adds three addresses that act, and more fields for a run and a question.

   | Request | Answer |
   |---|---|
   | `GET /api/status` | The version of Koba, the time of the last good read, the number of open questions, and for each repository: its name, and the number of open tickets, started tickets, tickets that wait for the owner, and tickets in work on this computer |
   | `GET /api/tickets` | Each open ticket: repository, number, title, URL, state, what it waits for, step, and the state of its active agent. `?repository=OWNER/NAME` gives one repository. A blank name gives the status 400, and not all repositories |
   | `GET /api/tickets/OWNER/NAME/NUMBER` | One ticket, as in decision 6 |
   | `GET /api/questions` | The questions that wait for the owner, as on Home |
   | `GET /api/pages`, `GET /api/pages/NAME` | What a page of Koba shows, see [K52](k52-read-everything-through-mcp.md) |

5. **The state is the state of the page.** It includes the work of the agent, as `Koba.Board.with_agent/2` and
   `Koba.Work.step/2` give it. A read of the API starts no read of GitHub, Linear, or Git.
6. **One ticket has these parts:**
   - the ticket: its state, the rule and the evidence of the state, its step, and its pull requests;
   - the newest run: its state, step, start, end, and cost, and for each of the 20 steps the state, the summary,
     the number of tries, the decisions with their reasons, the time of work, and the cost;
   - the earlier runs: only the state, the start, the end, and the cost;
   - the open questions. A question that does not stop the work yet says before which step Koba needs the answer.

   The time and the cost of a step include all its tries, because each try used them. The time of work is in
   seconds, and it does not include the time when the computer slept. The summary is only from the result of a
   step: without a result, such as after a failure, there is none, because the message can be text of a session.
   The cost is in US dollars at API prices.
   A run without separate steps (K17) has no list of steps, and a ticket without a run has no run.
7. **Some data stays in Koba.** The API does not give the messages to an agent, the events and the text of a
   session, the screen of a terminal, a path of this computer, or the difference of a control file (K28). For
   such a difference, the question says that the page shows it.

**Access**

8. **The API answers only when all of these are true:**
   - the peer address is loopback;
   - the `Host` is `localhost`, `127.0.0.1`, or `[::1]`, with or without a port;
   - no header of a proxy is there: `forwarded`, `x-forwarded-*`, `x-real-ip`, or `tailscale-*`;
   - the request has no `Origin`, or its `Origin` is the address of the request itself;
   - the header `Authorization: Bearer KEY` has the key.

   A person that Tailscale names gets no access here, although K17 permits this person on the pages.
   In the server mode of [K36](k36-sign-in-to-the-server.md), the session of the owner replaces these rules.
9. **A refused request gets the same short answer for each address under `/api`,** also for one that does not
   exist. The status is 401 for the key, and 403 for the other rules. The check comes before Koba reads the body
   and before each action. No answer has a header that permits another site to read it.
10. **Koba makes the key at its start, when the file `~/.koba/api-key` is missing.** The key has 256 random bits.
    The folder has the mode 0700, and the file has the mode 0600 from its first moment. Two servers of one user
    use the same key.
11. **Koba reads the file for each request.** Without the file, or when another user can read or write it, the
    API refuses each request. The log then says why, without the key. To get a new key, remove the file and
    start Koba again.
12. **The key is only in its file and in the header.** Koba does not accept it in a URL. It is never in a log, an
    answer, or the page of an error, also in development, where the page of an error shows the headers of a
    request.
13. **No cache keeps an answer:** each one has `cache-control: no-store`.

**The command**

14. **`koba` is one file, `bin/koba`, in Perl with only its standard modules.** The programs in `priv/work` use
    the same Perl of the system. The command needs no Elixir and no mise, so it works in each folder and starts
    at once. It has no logic for the state: it shows what the API says.
15. **The command connects only to `127.0.0.1`.** The port is 4150, or the value of `KOBA_PORT`. It ignores the
    proxy settings of the terminal and follows no redirect, so the key does not leave this computer. The key is
    not in an argument, because other users can see the arguments of a program.
16. **`koba status` gives short text:** the open questions, the tickets that wait for the owner, the agents that
    work, and one line for each repository that has started work.
    **`koba show OWNER/NAME#NUMBER`** gives the state, the step, the open questions, and one line for each step
    that started, with its time and cost, and its decisions. The number of a Linear ticket is a text, such as
    `APP-7`.
17. **`--json` gives the answer of the API without a change,** and nothing else on the standard output.
18. **Text from outside cannot control the terminal.** The command removes control characters from each text of a
    ticket or an agent before it shows it.
19. **Each result has its own exit status,** and the text of an error goes to the standard error.

    | Status | Meaning |
    |---|---|
    | 0 | The answer is complete |
    | 1 | Another error, for example an answer that is not JSON |
    | 2 | Wrong arguments. The command shows how to use it |
    | 3 | Koba does not answer on this port |
    | 4 | Koba does not know this ticket |
    | 5 | The key is missing, or Koba refused the request |

    [K31](k31-act-from-outside.md) adds the statuses 6 to 10.

**Later parts, from the issue**

20. **Part 2, now in [K31](k31-act-from-outside.md):** `start` calls the same function as the button. When
    a ticket has an active run, it gives this run and starts nothing. `wait` ends when the run is done, failed, or
    needs a person, and each case has its own exit status that is not in the table above.
21. **Part 3, now in [K33](k33-use-koba-through-mcp.md):** an AI application can read, and it can start
    a ticket. It has no tool to answer a question, permit an action without evidence, stop a run, change a
    setting, or send to Discord. An answer marks text of a ticket or an agent as data.

## Limits

- Each program of the same user can read the key, also an agent. The key stops other users and web pages, and
  not a program of this user.
- Koba cannot see a raw tunnel, such as SSH port forwarding, as in K26. Such a request still needs the key.
- The pinned versions have 7 known advisories. The corrections are in `ash` 3.43.0 and `ash_json_api` 1.9.0,
  which are younger than 7 days. Decision 3 keeps their functions out of use. They are 7 days old on 2027-01-02,
  and the upgrade is not a part of K31.
- The command sends the key to the program that listens on its port of loopback. When Koba does not run, another
  program of this computer can listen there. If this happens, make a new key, as in decision 11.
- The state is as old as the last read of the tracker, as on the pages. The answer has the time of this read.
- Koba finds a path in a text of an agent by its form. An unusual path can stay in the text.
- The API gives open tickets in the list. One closed ticket is still there by its number, when Koba knows it.
- The name of a repository must have the same letter case as on the page.
- The command is not in the `PATH` by itself. The README says how to make a link to it.
- This part changes no control file: not `mise.toml`, not `.koba/`, and not `.github/`.

## Criteria

These are the criteria of part 1. Parts 2 and 3 add their own ones. K31-AC18 replaces the list of actions in
K29-AC2, and K29-AC15 is then only for the addresses of this spec. All data in the tests is synthetic, and each
test has its own home folder.

```gherkin
Scenario: K29-AC1 The packages work together
  Given the pinned versions of ash and ash_json_api, with jido 3.0.0-beta.3
  When Koba starts and a request with the key asks for the status
  Then the answer has the status 200, and the data comes from the present functions and tables

Scenario: K29-AC2 A small domain
  Given the Ash domain of the API
  Then it has only the four read actions, and no data layer, policy, attribute, or relationship
  And a filter, a sort, or a selection of fields in the request does not change the data

Scenario: K29-AC3 The status
  Given two repositories, with a started ticket, a ticket that waits for the owner, and an open question
  When a program asks for /api/status
  Then the numbers of each repository are the same as on Home, and the version and the time of the read are there

Scenario: K29-AC4 The tickets
  Given open tickets of GitHub and Linear in two repositories
  When a program asks for /api/tickets, and then for one repository
  Then the first answer has all of them, and the second one has only those of the repository
  And a request with a blank name of a repository gets the status 400

Scenario: K29-AC5 The same state
  Given a ticket without an agent, and tickets whose agent works, asks, failed, and is done, and a closed one
  When the page, the API, and koba show give each ticket
  Then the state and the step are the same in all three

Scenario: K29-AC6 One ticket with its steps
  Given a run with a step that had two tries, decisions, time, and cost
  When a program asks for this ticket
  Then each of the 20 steps has its state, and this step has its decisions with their reasons
  And its time and its cost are the sum of both tries

Scenario: K29-AC7 Tickets without steps
  Given a ticket without a run, one with a run without separate steps, and one with two runs
  When a program asks for each ticket
  Then the first one has no run, the second one has a run without a list of steps
  And the third one has the newest run and a short entry for the earlier one

Scenario: K29-AC8 The open questions
  Given a question that stops an agent, a question of a terminal, and a question that is needed only later
  When a program asks for /api/questions, and for each ticket
  Then the first two are in the list, as on Home
  And the ticket of the third one shows it with the step that needs the answer

Scenario: K29-AC9 Data that stays in Koba
  Given a run with a message, events, a folder, and a question with the difference of a control file
  When a program asks for all four addresses
  Then no answer has one of them, and the question says that the page shows the difference

Scenario: K29-AC10 No key
  Given a request without a key, with a wrong key, and with the right key only in the URL
  When it asks for a known, an unknown, and a missing address under /api
  Then each answer has the status 401 and the same text, and no action ran

Scenario: K29-AC11 Another host, site, or proxy
  Given the right key
  When a request has another Host name, the Origin of another site or null, a header of a proxy, or a peer
    address that is not loopback
  Then the answer has the status 403, no data, and no header that permits another site, and no action ran

Scenario: K29-AC12 The file of the key
  Given a home folder without a key
  When Koba starts, and a second server of the same user starts
  Then the folder has the mode 0700, the file has the mode 0600, and both servers use the same key
  And a start with a key in the file does not change it

Scenario: K29-AC13 A file that is not private
  Given a file of the key that is missing, empty, or readable for another user
  When a request comes with any key or with an empty one
  Then Koba refuses it, and the log says why without the key

Scenario: K29-AC14 The key stays secret
  Given a request with the right key
  When it succeeds, when an action has an error, and when its body is not valid JSON
  Then the key is not in the answer and not in the log, also with the page of errors for development

Scenario: K29-AC15 Only read
  Given the right key
  When a request uses POST, PUT, PATCH, or DELETE for each address, or names an unknown ticket
  Then no run starts, no table changes, and an unknown ticket gives the status 404
  And a read asks nothing from GitHub, Linear, or Git

Scenario: K29-AC16 koba status
  Given a Koba that works, with an open question and an agent that works
  When a person writes koba status in another folder
  Then the short text shows both, and the exit status is 0

Scenario: K29-AC17 koba show
  Given a ticket of GitHub with a run, and one of Linear
  When a person writes koba show with OWNER/NAME#7 and with OWNER/NAME#APP-7
  Then the text shows the state, the step, the questions, the decisions, the time, and the cost

Scenario: K29-AC18 Output for a program
  When a program uses --json with each command
  Then the standard output is exactly the answer of the API

Scenario: K29-AC19 The exit status
  Given wrong arguments, a port without Koba, an unknown ticket, a missing key, a wrong key, and an answer
    that is not JSON
  Then the exit statuses are 2, 3, 4, 5, 5, and 1
  And each text goes to the standard error and has no key

Scenario: K29-AC20 The key does not leave this computer
  Given proxy settings in the terminal, and a server that answers with a redirect
  When a person uses a command
  Then only the server on 127.0.0.1 gets the request, and the key is not in the arguments of a program

Scenario: K29-AC21 Text that is not safe
  Given a title and a decision with control characters of a terminal
  When koba show prints them
  Then the text has none of these characters

Scenario: K29-AC22 The pages stay as they are
  Given the API in the same server
  When a person opens each page
  Then the page works without the key, and it calls no action of the Ash domain
```

## Plan

This plan is only for part 1. Each change starts with its tests, and they fail first. Each one leaves all tests
green. The commits say `Refs #43`, because parts 2 and 3 come later.

| # | Change | Where | Tests |
|---|---|---|---|
| 0 | Before the first change of code: measure the median time of 20 requests for Home, Tickets, and one ticket, with synthetic data. Keep the program and the data for the second measurement | A scratch folder, and the numbers in `evidence/k29/NOTES.md` | |
| 1 | The two packages with their exact versions, and their configuration: `ash_domains`, `default_string_length_count: :codepoints`, and the MIME type of JSON:API. The domain `Koba.Api`, the resource `Koba.Api.State` with four generic actions that give a map, and `KobaWeb.ApiRouter`. First only the status has real data | `mix.exs`, `mix.lock`, `config/config.exs`, `.formatter.exs`, `lib/koba/api.ex`, `lib/koba/api/state.ex`, `lib/koba/api/answer.ex`, `lib/koba_web/api_router.ex` | `api_test`: AC1, AC2 |
| 2 | The key. `Key.create/0` runs at the start of Koba, but not in the tests. `Key.check/1` reads the file for each request | `lib/koba/api/key.ex`, `application.ex` | `api_key_test`: AC12, AC13 |
| 3 | The plug `KobaWeb.Api`. It answers each request under `/api`, and it is the first plug of the endpoint. `Access.local?/1` becomes public, and both use it | `lib/koba_web/api.ex`, `endpoint.ex`, `access.ex` | `koba_web/api_test`: AC1 with a request, AC10, AC11, AC14, AC15, AC22 |
| 4 | The answers for the status, the tickets, and the questions, as plain functions without Ash | `lib/koba/api/answer.ex` | `api_test`: AC3, AC4, AC8 |
| 5 | The answer for one ticket, and the removal of data that stays in Koba | `lib/koba/api/answer.ex` | `api_test`: AC5 (page and API), AC6, AC7, AC8, AC9. `koba_web/api_test`: AC15 (404) |
| 6 | The command | `bin/koba`, with the mode 0755 | `api_command_test`: AC5 (command), AC16 to AC21 |
| 7 | The README: what the command does, how to make a link to it, `KOBA_PORT`, the key, and the four addresses. The line in `CHANGELOG.md` | `README.md`, `CHANGELOG.md` | |
| 8 | The look at Home and a ticket in a real browser, the output of both commands, and the second measurement | `evidence/k29/` | A real browser at 1280 and 375 pixels |

No request from outside reaches the domain before change 3, so no commit gives data without the check of the
access.

**How each part works**

- **The plug.** It comes before the static files, the code reloader, the check of the migrations, and the body
  parser. So the page of errors for development never gets a request of the API. It does this in order:
  1. The other rules of decision 8 give 403. Then the key gives 401.
  2. A method that is not GET gives 405, and Koba does not read the body.
  3. It removes all headers of the request, and all parameters except `repository` of `/api/tickets`. So the key
     and a filter, a sort, or a selection of fields never come to Ash.
  4. It calls `KobaWeb.ApiRouter`. It catches each error itself, writes only the error and not the request to
     the log, and gives a short 500.
- **The file of the key.** Koba writes a new file with a random name in the folder, with the mode 0600 before it
  has the key. Then it makes a hard link with the name `api-key`, and removes the first name. The link fails when
  another server was first, and Koba then uses that key. An error does not stop the start of Koba: it goes to the
  log. The check refuses a symbolic link, a file that another user can use, and a text that is not a key of
  Koba. It compares in constant time.
- **The answers.** The status and the tickets come from `Board.report/1`, `Board.with_agents/2`, and
  `Work.step/2`, with `Work.active/0` and `Work.asking/0`, as on Home. One ticket uses `Board.ticket/2`,
  `Board.with_agent/2`, `Work.runs/2`, and `Work.Story.read/1`, as on its page. The time and the cost of a step
  are the sums of `worked` and `cost` in its `tries`.
- **The questions.** The list has one entry for each question, with its ID, because part 2 needs it. The status
  counts these entries. Home counts the tickets with a question, so its number can be smaller.
- **Data that stays in Koba.** `Answer` names each field that it gives, and never gives a whole row. It gives no
  `control` of a question, but it says that the page shows a difference. In texts of an agent, it replaces an
  absolute path of this computer with `[path]`.
- **The command.** The text of `koba status` needs the status, the tickets, and the questions, so it asks three
  times. `koba status --json` gives only `/api/status`. A wrong `KOBA_PORT` gives the exit status 2.
  `HTTP::Tiny` gets `proxy`, `http_proxy`, and `https_proxy` as undefined, and `max_redirect` 0.

**How the tests work**

- `test/support/api_fixture.ex` gives a home folder with a key, synthetic tickets and runs, and a real server on
  a free port of loopback. A second small server gives a redirect, text that is not JSON, or a late answer. No
  test uses port 4150 or the key of the owner.
- "No action ran" and "a page calls no action" use the telemetry event of Ash for an action. A good request in
  the same test must give this event, so the test cannot pass by mistake.
- AC14 also puts the plug behind `Plug.Debugger` in the test, because `debug_errors` is off in tests. An action
  without a database gives the error.
- AC15 compares the rows of the tables before and after. False `git` and `gh` programs write down each call, and
  there must be none. A false address of each tracker must get no request.
- AC20 gives proxy variables to the command, and looks at its arguments with `ps` while the server waits.

**Risks to test**

- `ash_json_api` answers a request with the content type `application/json` with 415. The plug removes the
  headers, so a test sends this header.
- Ash removes the spaces of a text and makes nil from a blank one. The arguments switch this off, so a blank
  part of an address is an unknown ticket, and `%207` is not ticket 7.
- An unknown ticket must give 404, but another error of the store must give 500 and not 404.
- A new package can make the pages slower. Changes 0 and 8 measure them.
- #59 changes the Git fixture of the tests, and its release `0.22.2` changes `CHANGELOG.md`, `mix.exs`, and both
  tables of specs. After the rebase, run all tests again. This change does not touch the Git fixture.

**Control files:** this change touches none: not `mise.toml`, not `.koba/`, and not `.github/`.

Run the tests of one file during the work. At the end, run all tests in parts. Parts at the same time need a
separate copy and a separate `KOBA_TEST_DATABASE` for each one, and `ELIXIR_ERL_OPTIONS="+S 4:4"`. Never run two
of them in one checkout.

## Proof

The tests have the identifiers in their names. The tests of the command run the real `bin/koba` against a server
on a free port of loopback, and never against port 4150.

`evidence/k29/` gets the output of both commands with synthetic data, and a look at Home and a ticket in a real
browser. It also gets the median time of 20 requests for Home, Tickets, and one ticket, before and after the
change, on the same computer with the same data. An increase of more than 10% needs an explanation or a
correction, because the pages must not be slower.
