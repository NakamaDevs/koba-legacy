# K31: Start, follow, and answer a ticket from the API and the command

Issue: #62, part 2 of #43. Release: `v0.24.0`. State: released.
Changed by [K55](k90-one-true-state.md): `koba show --now` reads one ticket from its tracker, and the status 11 of `koba wait` says that all steps
ended while the ticket is still open.

## Goal

A person or a script starts a ticket, follows it, stops it, and answers its questions from a terminal. A new
ticket can start at once, without a wait for the next read. A program never gets the power of the owner to
permit an action that the gate refused.

## Decisions

[K29](k29-use-koba-from-outside.md) stays, with its access rules, its key, its small part of Ash, and its
versions. The upgrade of `ash` and `ash_json_api` is not in this ticket: the versions with the corrections are 7
days old on 2027-01-02. This spec changes K29 only where it says so.

**The addresses**

1. **There are three addresses that act.** Each one is a `POST` with a JSON object. All other addresses only
   read, as before.

   | Request | Body | What it does |
   |---|---|---|
   | `POST /api/tickets/OWNER/NAME/NUMBER/start` | `kind`, `place`, `step`, `message`, each one optional | Starts a run, or gives the active run |
   | `POST /api/tickets/OWNER/NAME/NUMBER/stop` | Empty object | Stops the active run |
   | `POST /api/questions/ID/answer` | `answer` | Answers one question |

2. **The access check of K29 comes first,** with the same answers 403 and 401. Then Koba checks the method, and
   only then it reads the body. `GET` for an address that acts gives 405, and so does `POST` for one that reads.
3. **The body must be of the type `application/json` and at most 16,000 bytes.** Another type gives 415, and a
   longer body gives 413. A body that is not an object, an unknown field, or a wrong value gives 400. Koba does
   nothing then. A wrong value never becomes a default value.
4. **An action that Koba does not do gives 409,** with a code and a text that says why. The text has no path of
   this computer and no text of the request.

**Start**

5. **`start` calls the same function as the button, with the same default values:** the place and the Rex server
   of the page Agents, the kind `feat`, step 1, no message, and separate steps (K23). One function gives these
   values to both. The request cannot select the Rex server or permit a push.
6. **When the ticket has an active run, Koba gives this run and starts nothing.** The answer has `started: false`
   and the state of the run. The other values of the request have no effect, and the command says so. A run that
   waits, also at its end, is active, as on the page. Two requests at the same time start one run.
7. **For a ticket that Koba does not know, Koba first reads the open tickets of its repository,** from GitHub and
   Linear, with the present read. Then it starts the ticket. Without the ticket in this read, the answer is 404,
   and nothing starts. An error of the tracker gives 409, and it does not look like a missing ticket.
   Koba reads only a repository that it already knows, one at a time, and not more than one time in 10 seconds
   for each repository. A request before that gives 409 with the time to wait.
8. **A ticket that Koba knows as closed does not start.** The answer is 409.

**The yes of the owner**

9. **The API answers only two kinds of questions:** a question of an agent with the reason `product_choice`, and
   the question of Koba about a limit (`koba:limit`). All others need the page:

   | Question | Why |
   |---|---|
   | `koba:evidence`, `koba:control` | The gate refused an action, and the answer can permit it |
   | `koba:owner` | The owner says that a test or an approval is good |
   | `release_without_evidence`, `destroys_data`, `cost_or_public` | The agent asks for a permission |
   | A question without a reason, with an unknown reason, or of a terminal | Koba cannot know what the answer permits |

   This is a list of what is permitted, so a new kind of question is refused until a spec permits it.
10. **Koba refuses each answer to such a question, also "Stop", "Take it out", and other words.** It says that
    only the page can answer. The question stays as it is. The process that saves the answer does this check, and
    not only the command or the address.
11. **A new run is not a way around a refusal.** A new run makes a new plan, and this plan could name the refused
    file. So the API does not start a ticket when its newest run has a question that needs the page, and this
    question is open, was closed by a stop, or has the answer "Stop". This is also true after a `stop` from the
    API. The answer is 409, and the page can still start the ticket.

    The API starts a ticket only when each question and the last action of each step 12, 16, and 17 of the newest
    run permits it. An action is a program of such a step, and not a session of Claude. **The tables say what is
    permitted, and each other state refuses, also an unknown or a new one.** One line with "No" is enough to refuse.
    "None" means that Koba has no such value. "Each" means each value, also none or a new one.

    **Table 1: the last action of a step.** The decision is `result` in the proof of the gate. With `failed`, the
    gate permitted the action, and the action failed. Without a decision, only the statuses 1 and 13 say that the
    program ended before the gate. Status 10 is not a result: the action waits, and then the gate checks it again.
    For the state `returned`, table 2 decides.

| State of the action | Decision of the gate | Status | The API can start |
|---|---|---|---|
| `starting`, `working`, `waits`, `stopped` | each | each | No |
| `changes_needed`, `not_needed`, a new one | each | each | No |
| `done`, `nothing_to_do`, `base`, `handed_over` | each | each | Yes |
| `failed` | `failed` | 1 to 9, 11 to 255 | Yes |
| `failed` | `failed` | 0, 10, none | No |
| `failed` | `done`, none | 1, 13 | Yes |
| `failed` | `done`, none | 0, 2 to 12, 14 to 255, none | No |
| `failed` | `started`, `missing`, a new one | each | No |

    **Table 2: the gate refused the action (`returned`).** "Again" means that Koba would ask the owner now, because
    the same refusal came before. "A decision of the owner" is a question `koba:evidence` about this action with
    "Yes" in table 3. Koba never asks this for a control file, and such an answer would not permit it.

| What is missing | What comes after the refusal | The API can start |
|---|---|---|
| A control file | Nothing | No |
| A control file | Another attempt | No |
| A control file | A decision of the owner | No |
| A condition without a step | Nothing | No |
| A condition without a step | Another attempt | No |
| A condition without a step | A decision of the owner | Yes |
| A condition with a step, and one without | Nothing | No |
| A condition with a step, and one without | Another attempt | No |
| A condition with a step, and one without | A decision of the owner | Yes |
| Only conditions with a step | Nothing | Yes |
| Only conditions with a step | Another attempt | Yes |
| Only conditions with a step | A decision of the owner | Yes |
| The same condition with a step again | Nothing | No |
| The same condition with a step again | Another attempt | Yes |
| The same condition with a step again | A decision of the owner | Yes |
| Koba does not know it | Nothing | No |
| Koba does not know it | Another attempt | No |
| Koba does not know it | A decision of the owner | No |

    **Table 3: a question.** `answer` is an answer on the page that is not "Stop". `message` is a message on the
    page, and `terminal` is an answer in the terminal. With `replaced`, the question is not necessary any more. For
    `koba:control`, "Take it out" is a no, and "Do it" is only for exactly that change.

| Reason of the question | How it ended | The API can start |
|---|---|---|
| `product_choice`, `koba:limit` | each | Yes |
| `koba:control` | each | No |
| `koba:evidence`, `koba:owner`, a new one, none | open, `stop`, `agent`, `api`, "Stop", a new one | No |
| `koba:evidence`, `koba:owner`, a new one, none | `answer`, `message`, `terminal`, `replaced` | Yes |
| `release_without_evidence`, `destroys_data`, `cost_or_public` | open, `stop`, `agent`, `api`, "Stop", a new one | No |
| `release_without_evidence`, `destroys_data`, `cost_or_public` | `answer`, `message`, `terminal`, `replaced` | Yes |

    **Table 4: the moment of the stop.** A stop does not read the last lines of the action. The page can start the
    ticket in each case.

| When the stop comes | What Koba has | The API can start |
|---|---|---|
| Before the first action | No action | Yes |
| During the action | `stopped` | No |
| After the action, and before Koba read its result | `stopped` | No |
| After Koba read the result, and before a question | The result | As in tables 1 and 2 |
| After the question | The result and the question | As in tables 1, 2, and 3 |

12. **No other way exists.** The API cannot accept all recommendations, send a message to a run, send it to
    another step, permit a push, press a key in a terminal, or trust a repository.
    [K84](k84-act-through-mcp.md) changes this for a message and a step, with the rule of decision 11.

**Answer**

13. **For `product_choice`, the answer is the name of an answer or other words, as on the page.** For
    `koba:limit`, it is only a name, because other words become "The owner says" for all later sessions.
14. **The run records where the answer came from:** `closed_by` is `api`. The page says "from the API" at this
    answer, and the later sessions read "An answer from the API", and not "The owner".
15. **Each question in the API has `only_page`,** true or false. `koba show` says it and shows the ID of each
    question that the API can answer.
16. A second answer, or an answer to a closed question, gives 409 and changes nothing. An unknown ID gives 404.

**Stop**

17. **`stop` calls the same function as the button.** The worktree and the conversation stay. Without an active
    run, the answer is 409 with the code `no_run`.

**The commands**

18. The words are the same for GitHub and Linear tickets:

    ```sh
    koba start  'OWNER/NAME#NUMBER' [--kind KIND] [--place headless|rex] [--step N] [--message TEXT] [--json]
    koba wait   'OWNER/NAME#NUMBER' [--json]
    koba stop   'OWNER/NAME#NUMBER' [--json]
    koba answer 'OWNER/NAME#NUMBER' 'ANSWER' [--question ID] [--json]
    ```

19. **`koba answer` needs `--question` only when the API can answer more than one open question of the ticket.**
    Without it, the command then changes nothing, shows the questions with their IDs, and ends with the status 2.
    An ID of another ticket is also a wrong argument. The answer for one ticket has `closed_questions`, the IDs of
    its closed questions, so the command knows a second answer from a wrong ID.
20. **`koba wait` ends when the run is done, failed, or needs a person.** The run of one ticket in the API gets
    its `id` and its `phase`, which is the same as on the page (`Koba.Work.phase/2`). The command asks every few
    seconds, and shows each new step on the standard error. It decides only by the phase:

    | Phase | Result | Exit status |
    |---|---|---|
    | `works` | The command waits. This includes a limit of Claude and a review of another person | None |
    | `done` | All steps are done | 6 |
    | `failed` | The run failed | 7 |
    | `decision`, `test`, `message` | The run needs a person. The command shows the questions | 8 |
    | `stopped`, `interrupted`, `ended`, or no run | No run works, and none waits for a person | 9 |

    An open question that a later step needs does not end the wait while the run works.
21. **`wait` follows the run that it saw first.** When another run replaced it, the status is 9.
22. **A restart of Koba does not end the wait.** After the first good answer, the command asks again when Koba
    does not answer, gives an error of the 500 group, or gives text that is not JSON. After 10 minutes without a
    good answer, the status is 3. The first request does not wait: without Koba, the status is 3 at once.
23. **After an answer that lets the run go on, the phase is `works` at once.** Without this, a `koba wait` directly
    after `koba answer` could see the old state and end with the status 8.
24. **The exit statuses of K29 stay, and these are new:** 6 to 9 as above, and 10 when Koba did not do the action.
    `koba start` that gives an active run has the status 0. `koba stop` without an active run has the status 9.
25. **The command never sends an action again by itself.** When no answer comes in time, it says that the action
    can be done, and names `koba show`. A second `koba start` is safe.

**Read now**

26. **The page Tickets has a button "Read now".** It starts the task "Read the tickets" of [K12](k12-tasks.md),
    and the page shows the new tickets without a reload.
27. **Koba starts no such read while one works, and in the first 60 seconds after the last one.** The page then
    says when the next read can start. The server has this limit, and not the browser, so it is also there for
    two pages and for the same task on the page Tasks. The regular read each 30 minutes has no limit.

**The slower pages**

28. **Koba finds why the pages became 4 to 5% slower with v0.23.0.** The first thing to test is the code reloader
    of the development mode, which looks at each package for each page. When the correction is small, it is in this
    release, with a test. When it is not, `evidence/k31/` has the cause and the measurement, and a new ticket
    has the correction.

## Limits

- An agent of this user can read the key. So it can start and stop each ticket, use the allowance of the models,
  and answer a `product_choice` or a limit. It cannot permit an action that the gate refused.
- After an API stop during step 12, 16, or 17, only the page can start the ticket, also when the gate refused
  nothing. The same is true when the gate or its program ended without a decision, for example with a signal.
- "Go on" for a limit starts the count from zero. A program can do this again and again, and each time costs.
- An agent can also use the pages with a browser on this computer. This spec does not change that.
- The message of `start` is text for the sessions, as from the page. The gate does not read it.
- A new run does not know what an earlier run of the ticket pushed. This is the same on the page.
- Decision 7 reads all open tickets of one repository, and not only one ticket. One read serves the list, the
  state rules, and Linear, and no second way to save a ticket is necessary.
- A Linear ticket is found only when its project belongs to the repository in `koba.json`, or when local work
  names it.
- A headless run without separate steps ends with a restart of Koba. `wait` then gives 9.
- The arguments of a program are visible to other users of this computer, also `--message` and an answer.
- `AGENTS.md` must say that an agent uses `start`, `stop`, and `answer` on a real tracker only with the yes of the
  owner, as for the button.

## Criteria

All tickets in the tests are synthetic. Each test has its own server, home folder, port, and the variable
`KOBA_SESSION_PREFIX=test-`. No test uses port 4150 or the key of the owner.

```gherkin
Scenario: K31-AC1 The same run as the button
  Given two equal tickets, and a setting with a place and a Rex server
  When the button starts the first one, and koba start starts the second one, each without other values
  Then both runs have the same mode, place, server, kind of branch, first step, and message
  And with a kind, a place, a step, and a message, both runs are also the same

Scenario: K31-AC2 A second start
  Given a ticket with an active run
  When koba start comes again, also two times at the same moment, and also when the run waits
  Then each answer has the active run, no new run or program starts, and the exit status is 0
  And two first starts at the same moment make one run

Scenario: K31-AC3 A ticket that is new
  Given a ticket that the tracker got after the last read
  When koba start names it
  Then Koba reads its repository one time, saves the ticket, and starts it
  And the regular read is not necessary

Scenario: K31-AC4 A ticket that does not exist
  Given a number that the tracker does not have, a repository that Koba does not know, a closed ticket, and a
    tracker with an error
  When koba start names each one
  Then no run starts, and the exit statuses are 4, 4, 10, and 10
  And a second try in 10 seconds, and a repository that Koba does not know, cause no read

Scenario: K31-AC5 The gate stays closed
  Given a run whose gate refused an action, one with koba:evidence and one with koba:control
  When a request with the correct key answers "Do it", each other answer, and other words
  Then each answer is 409 with the code only_page, and the question is still open
  And the input of the gate has no yes, and the real gate refuses the action again
  And "Do it" on the page still permits it

Scenario: K31-AC6 Only the known questions
  Given open questions with koba:owner, release_without_evidence, destroys_data, cost_or_public, no reason, and
    an unknown reason, and a question of a terminal
  When a request with the correct key answers each one
  Then Koba refuses each one, also in a direct call of the function that saves an answer from the API

Scenario: K31-AC7 No way around the gate with a new run
  Given a run with an open question that needs the page
  When a program stops the run with the API and starts the ticket again, also with a message that permits the file
  Then no new run starts, and the exit status is 10
  And the same is true when the owner answered "Stop" or "Take it out" on the page
  And the same is true when the stop comes after the refusal of the gate and before the question
  And the same is true when the stop comes before Koba reads this refusal
  And the same is true when Koba asked a limit after actions without a result, and a program answers "Stop"
  And the same is true for each other line with "No" in the tables of decision 11, and for no line with "Yes"
  And the button on the page can start the ticket

Scenario: K31-AC8 Answers from the API
  Given a run with a product_choice, and a run with koba:limit
  When koba answer gives the name of an answer to each one, and other words to the first one
  Then each run goes on, closed_by is api, and the page says that the answer came from the API
  And a later session reads it as an answer from the API, and not as words of the owner
  And other words for koba:limit change nothing

Scenario: K31-AC9 Which question
  Given a ticket with two questions that the API can answer, and one that needs the page
  When koba answer has no ID, then the ID of another ticket, and then a correct ID
  Then the first two have the exit status 2 and change nothing, and the third one answers only this question
  And a second answer to it has the exit status 10, and the first answer stays

Scenario: K31-AC10 Stop
  Given a ticket with an active run
  When koba stop names it two times
  Then the run is stopped, its worktree is there, and the exit statuses are 0 and 9

Scenario: K31-AC11 The ends of a wait
  Given runs that end as done, as failed, with a question, with the test of the owner, and as stopped
  When koba wait follows each one from its work to its end
  Then it ends by itself with 6, 7, 8, 8, and 9
  And a ticket without a run gives 9

Scenario: K31-AC12 A wait that goes on
  Given a run that works, with a question that only a later step needs
  When the run waits for the limit of Claude, and then for a review of another person
  Then koba wait does not end

Scenario: K31-AC13 A restart during the wait
  Given koba wait for a run with steps
  When Koba stops, its port gives nothing and then errors, and Koba starts again
  Then the command still waits, and it ends with the correct status after the end of the run
  And without a new start of Koba, it ends with 3 at its limit

Scenario: K31-AC14 A wait after an answer
  Given a run that waits for one answer
  When koba answer gives it, and koba wait starts directly after it, before the next step starts
  Then koba wait does not end with 8 for the old question

Scenario: K31-AC15 Another run
  Given koba wait for a run
  When this run stops, and another run of the ticket starts
  Then the command ends with 9

Scenario: K31-AC16 No access
  Given an address that acts, with a correct body
  When a request has no key, a wrong key, another Host name, the Origin of another site, or a header of a proxy
  Then the answer is 401 or 403, no run starts or stops, no question changes, and Koba reads no tracker

Scenario: K31-AC17 A wrong request
  Given the correct key
  When a request has a wrong method, another content type, a body that is too long or not an object, an unknown
    field, or a wrong kind, place, step, or answer
  Then the status is 405, 415, 413, or 400, nothing changes, and the key and the body are not in the log

Scenario: K31-AC18 A small domain
  Given the Ash domain of the API
  Then it has only the four read actions of K29 and the actions start, stop, and answer
  And it has no data layer, policy, attribute, or relationship

Scenario: K31-AC19 Read now
  Given the page Tickets, and a ticket that the tracker got after the last read
  When a person selects "Read now"
  Then the ticket is on the page without a reload

Scenario: K31-AC20 The limit of Read now
  Given two pages, and the page Tasks
  When each one starts the read many times, during a read and directly after it
  Then Koba reads one time, and the page says when the next read can start
  And after 60 seconds the button reads again

Scenario: K31-AC21 Output of the commands
  When a program uses --json with start, stop, answer, and wait
  Then the standard output is exactly the last answer of the API, and an error is only on the standard error
  And koba --help names each command and each exit status
```

## Plan

Each change starts with its tests, and they fail first. Each one leaves all tests of its files green. The commits
say `Refs #62`. "Act" below is the new module `Koba.Api.Act`.

| # | Change | Where | Tests |
|---|---|---|---|
| 0 | Before the first change of code: measure the code reloader on a quiet computer, with v0.22.1 and v0.23.1 in turns. Find which part of it takes the time. Keep the program for change 10 | A scratch folder, and the numbers in `evidence/k31/NOTES.md` | |
| 1 | `Work.form/0` gives the default values of the form, and `Work.start_steps/2` adds them and the mode. The page and the API both call them | `work.ex`, `work_hook.ex` | `work_test`: AC1 (function). `agents_live_test` stays green |
| 2 | The rule for the API: `Work.Permission` (new) says if the API can answer a question, and if it can start a new run after this one. `Server.answer_from_api/2` checks this and saves `closed_by` as `api`. The state becomes `starting` at once. The texts for the page and for later sessions | `work/permission.ex`, `work.ex`, `server.ex`, `runner.ex`, `questions.ex`, `question.ex`, `evidence.ex`, `story_components.ex` | `permission_test` (new): AC6, AC7. `runner_test`: AC5, AC7, AC8, AC14. `evidence_test`: AC8. `story_live_test`: AC8 (page) |
| 3 | The read of one repository: the process `Koba.Observer.Once` | `observer/once.ex`, `observer.ex`, `observer/poller.ex`, `application.ex` | `once_test` (new): AC3, AC4. `application_test`: the list of processes |
| 4 | More fields: `id` and `phase` of the run, `only_page` of a question, and `closed_questions` of a ticket | `api/answer.ex` | `api_test`: AC8, AC9, AC11 |
| 5 | Act: `check/2` for the fields, and `start`, `stop`, and `answer`, as plain functions without Ash | `api/act.ex` | `api_act_test` (new): AC1 to AC4, AC6, AC7, AC10 |
| 6 | The three actions of the domain, and the plug: method, type, size, JSON, fields, and the statuses. Both in one commit, so that no address acts without its checks | `api.ex`, `api/state.ex`, `koba_web/api.ex` | `koba_web/api_test`: AC5, AC16, AC17. `api_test`: AC18 replaces K29-AC2 |
| 7 | The commands `start`, `stop`, `answer`, and `wait` | `bin/koba` | `api_command_test`: AC1, AC2, AC4, AC9 to AC15, AC21 |
| 8 | "Read now" and its limit | `tasks.ex`, `observer/poller.ex`, `tickets_live.ex` | `tasks_test`: AC20. `tickets_live_test`: AC19, AC20. `tasks_live_test`: AC20 |
| 9 | The texts: the rule for agents, the commands, the addresses, and the line of the change | `AGENTS.md`, `README.md`, `CHANGELOG.md` | |
| 10 | The slower pages: the correction when it is small, or the text of a new ticket in the notes | `evidence/k31/NOTES.md`, because no correction is small | The same program as in change 0 |
| 11 | The proof: the output of the commands, the pages in a real browser, and `mix precommit` | `evidence/k31/` | A real browser at 1280 and 375 pixels |

Changes 2 and 5 come before change 6, so the rule about the owner is there before the first address acts. Changes
0, 8, and 10 do not depend on the others.

**How each part works**

- **The permission.** `Work.Permission.answer?/1` is true only for `product_choice` and `koba:limit`.
  `start?/1` gets the newest run and looks at its questions and at the last action of each step that acts, as in
  the tables of decision 11. The tables are also in `permission_test`, which tests each combination and compares
  them with this spec. `Koba.Work.Server` calls
  `answer?/1` in its own process, directly before it saves. Act calls `start?/1` for the number of the ticket and
  for its earlier numbers (`aliases`), because a Linear ticket can get a new number.
- **The answer.** The order in the server is: unknown, closed, needs the page, wrong name for `koba:limit`, and
  then save. The API shows `[path]` in place of a path, so the server compares the answer with the shown name, and
  saves the real name. `Questions.answered/2` gets "answer" or "api", and the present calls keep "answer".
- **The phase after an answer.** The state becomes `starting` only when the run waits, no attempt is open, and the
  runner starts. With an open attempt, for example the test of the owner in step 15, the runner does not change the
  state again, and the run would look busy without end.
- **The start.** Act does this in order:
  1. An active run: give it.
  2. A ticket that Koba knows as closed: 409.
  3. A ticket that is not in the open list: read its repository one time, and look again. Without it: 404.
  4. `Permission.start?/1`: 409.
  5. `Work.start_steps/2`. After an error, look for an active run again, because another request can be first.

  A saved ticket that is not in the open list counts as unknown. The name of the repository is the one that Koba
  knows, because the store compares the letters exactly.
- **The read of one repository.** `Observer.Once` does one read at a time, keeps the time of the last one for each
  repository, and ends a read after 60 seconds. When it says "too early", Act looks at the ticket again before it
  gives the error, so two first starts both get the run. The read itself moves from the poller to
  `Observer.read/1`, and both use it. A test replaces the tracker with a setting, as with `:read_ticket`.
- **The plug.** It has one table of the addresses that act. After 403, 401, and 405, it checks the type, reads at
  most 16,000 bytes, and calls `Act.check/2`. Then it calls the action of the domain itself, with only the checked
  fields. The routes of Ash have no `POST`, because `ash_json_api` 1.8.0 needs one more package for each route
  that is not a `GET`. An action gives its error as `%{error: ...}`, and the plug takes the status from the code.
  For a `POST`, the log gets only the name of an
  exception and its places, because its text can have a value of the request.
- **The commands.** Without `--question`, `answer` reads the ticket first and selects the question. `start` waits
  120 seconds for an answer, because a read can be necessary. The standard output has the last answer only when
  its status is 200. `KOBA_WAIT_EVERY` and `KOBA_WAIT_LIMIT` give the seconds between two looks and the limit
  without Koba. Their defaults are 3 and 600, and the tests use small values.

  | Answer of the API | Exit status |
  |---|---|
  | 400, 413, 415 | 2 |
  | 401, 403 | 5 |
  | 404 | 4, and 10 for a question |
  | 409 | 9 for `no_run`, and 10 for all others |
  | No answer | 3 |

- **Read now.** The poller drops the message `run_now` in the first 60 seconds after the last read, so many clicks
  before the first read cannot make a queue of reads. `Tasks.start/1` gives the text with the time. Both use one
  function that looks at the last saved run of the task. The page listens to the changes of only this task, and a
  timer turns the button on again. The button is a SaladUI button with the ID `read-now`.

**How the tests work**

- `test/support/api_fixture.ex` gets a request with a body, a server that can stop and start again on the same
  port, and a command that runs in the background. The test changes the saved run, and the command must see it.
- **AC5 goes the whole way.** `runner_test` has a real repository, a false Claude, and the real `gate.pl`. Step 7
  changes `mise.toml`, which the plan does not name. The test sends each answer with the correct key. Then it
  looks at the question, at `owner_yes` and `owner_control` in the input, and at the commit of the server. It
  starts the real gate again with this input, and the gate must refuse. At the end, `Work.answer/2`, which the
  page calls, permits the change. The same test for `koba:evidence` has a criterion without a test.
- To show that a test can fail, remove the check in `Server` for a moment. AC5 and AC6 must then fail. Write the
  result in `evidence/k31/NOTES.md`.
- AC2 has two requests at the same time, for a known ticket and for a new one. It counts the runs, the programs,
  and the reads.
- AC16 and AC17 compare the rows of the tables before and after, and the false tracker must get no request.
- AC20 changes the saved time of the last read, and does not wait 60 seconds.
- K29-AC10, K29-AC11, and K29-AC15 get the three new addresses: `GET` gives 405 there.
- Each test has its own home folder and port. The server for the browser has these too, with
  `KOBA_SESSION_PREFIX=test-`, its own database, and only synthetic tickets. Nothing uses port 4150.

**Risks to test**

- An Ash action could remove spaces from an answer or a message. The arguments keep them, as in K29.
- `phase/2` needs the questions of the same run, and not those of an earlier run of the ticket.
- On Rex, a stop does not end the runner at once. It can still save a question on the stopped run. This question
  is open, so decision 11 applies.
- `Koba.Api.Key` and the plug are ready before the pollers. `wait` can then see a run whose program starts again,
  and its phase must be `works`.
- #60 (0.23.2) changes `CHANGELOG.md`, `docs/specs/README.md`, `story_components.ex`, and `watch_test.exs`. After
  the rebase, run the tests of the pages and of the runner again.

**Control files:** this change touches none: not `mise.toml`, not `.koba/`, and not `.github/`. It has no
migration and no new package. `mix.exs` gets only the version, in step 16.

During the work, run only the test files that a change touches. Step 9 does the full run.

## Proof

The tests have the identifiers in their names. The tests of the command run the real `bin/koba` against a server
on a free port. K31-AC5 runs the real `priv/work/gate.pl` in a synthetic repository, because a check of only the
answer does not prove that the action stays refused.

K31-AC18 replaces the domain of K29-AC2, and K33-AC2 of [K33](k33-use-koba-through-mcp.md) adds the
tools of MCP to it. K29-AC15 stays for the addresses that read.

`evidence/k31/` gets:

- the output of each command with synthetic data;
- the page Tickets with "Read now" and its limit, and a ticket with an answer from the API, in a real browser at
  1280 and 375 pixels;
- the cause of the slower pages, and the median time before and after a correction. Decision 28 has no criterion,
  because the time of a page depends on the computer and a test of it fails by chance.
