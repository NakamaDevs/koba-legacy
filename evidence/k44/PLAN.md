# K44: plan

Spec: [K44](../../docs/specs/k44-keep-the-board-current.md). Each change starts with its tests, which must fail first. The
name of a test has its identifier in full, for example `K44-AC2`. All names, accounts, and texts in tests are invented,
but the saved list of Atode is real and public.

The new code has the name `Koba.Upkeep`, because `Koba.Board` is already the list of tickets on the page.

## What I found for this plan

Read on 2026-12-28, without a change on GitHub:

- One GraphQL request gives all fields that the task needs, for issues and for pull requests. Its cost was 1 of 5,000.
- GitHub has a change for each field, and a way back: `updateIssue` and `updatePullRequest` (`milestoneId`, also null),
  `addLabelsToLabelable`, `removeLabelsFromLabelable`, `addAssigneesToAssignable`, `removeAssigneesFromAssignable`,
  `updateProjectV2ItemFieldValue`, and `clearProjectV2ItemFieldValue`. I called none of them.
- The 45 items of Atode are 34 issues and 11 pull requests with a milestone event of 2026-12-28. 15 have one component
  label, and its milestone is right for all 15. 3 have more labels, and 27 have none.
- **10 of the 11 pull requests are from `dependabot`.** Two of them, 140 and 163, have the same labels (`dependencies`,
  `dart`) and different milestones. Without their titles, no model can find both. So the proof of AC19 needs `dependabot`
  in `text_from`. Its texts are then only data for a model without tools.
- Older items show that a milestone of a person can differ from its label. For example, the issues 116 and 117 have one
  component label, and the milestones `Windows desktop app` and `Safari extension for macOS`.

## Decisions for the build

These fill gaps of the spec. Step 7 adds the ones with (S) to the spec.

1. (S) **The milestone rule and the label rule fill only what is empty.** They never replace a milestone. Only `status.work`,
   `stale`, and `assignee` make rows with "replaces" or "removes".
2. (S) **A row that cannot be selected does not go to "Left out".** Its reason is that GitHub does not have the value. It must
   come back as soon as GitHub has it.
3. (S) **After "Take back", the rows go to "Left out".** Without this, the next preview proposes the same changes again.
4. (S) **An open pull request is `started` work also for itself.** A repository can turn this off with `ignore`.
5. "Left out" compares the value on GitHub and the digest of the complete rules file. A new answer of the model alone does
   not bring a row back.
6. One job at a time for each repository: a preview, a run, or a "Take back".
7. Koba waits 1 second between two changes, as GitHub asks. The setting `:upkeep_pause` is 0 in tests.
8. The task has the ID `board:owner/name`, and its page is `/boards/:owner/:name`. The ID of a review cannot have `:`.

## The changes, in order

### 1. The rules file

- `lib/koba/upkeep/rules.ex`: `parse(text, statuses)` gives `{:ok, rules}` or `{:error, text}` with the name of the field.
  `digest/1`, `encode/1`, and `ending?(status, statuses)`. A status ends an item when its name is `Done`, in any case, or
  when `koba.json` gives it the meaning `Done`.
- It refuses an unknown field, a double milestone, `schedule`, a wrong type, a status of the end in each place, and
  `status`, `stale`, or `assignee` without `board`.
- `lib/koba/config.ex`: a repository gets `board`, with `schedule` and `model`. `check("board", value)` uses
  `Schedule.validate/1`. `github_issues: false` with `board` is an error. `encode/1` keeps the field, and leaves out nil.
- Tests: `test/koba/upkeep/rules_test.exs` for AC14 and the first part of AC11, with a table of wrong files.
  `test/koba/config_test.exs` for the field. `test/koba/setup/draft_test.exs`: a change on the page keeps `board`.

### 2. The read

- `lib/koba/upkeep/http.ex`: `read/2` tries again after a short error. Change 7 adds `write/2`, which never does. Both use
  `:tracker_options`, as the planner does. In tests, a request without these options is an error, so that no test can reach
  the real GitHub (a setting in `config/test.exs`). The errors are `{:refused, text}` for one item, `{:stop, text}` for the sign-in, a missing right, or
  the limit of requests, and `{:lost, text}` when no answer came.
- `lib/koba/upkeep/source.ex`:
  - `all(repository, config)` first reads the rules file from `HEAD`, and then all pages of open issues and open pull
    requests, open milestones, labels, and the board with the number of the file. One failed page is an error for all.
  - `item(id)` reads one item again, also when it is closed.
  - Without a rule about the board, the query does not ask for the board. A missing right gives the name of the right.
  - More than 20 labels or 10 assignees need a complete list. Read these items one by one.
- `Koba.GitHub.Client` stays as it is, because a test of K1 fixes its functions.
- Tests: `test/support/board_fixture.ex` is a false GitHub in the memory of the test. It has items, pages, and a board,
  writes down each request, does the changes, and can refuse, stop, or lose an answer. `test/koba/upkeep/source_test.exs`
  for the pages, the missing right, and AC1: no request has `mutation`.

### 3. The state of the work, and the rows

- `lib/koba/upkeep/facts.ex`: `state/3` gives `in_production`, `on_main`, `started`, or nil, the farthest one, from
  `Koba.Workspace.with_progress/4` and the open pull requests of this read. `activity/3` gives the newest comment, commit
  that names the item, pull request that names it, or change of the status. Without all of these, it is the time when
  the item was made. A link from another issue does not count.
- `lib/koba/workspace/local.ex`: `worked_at(directory, work)` gives the time of the newest commit of the local branches of a
  ticket. Koba asks this only for items that could be stale.
- `lib/koba/upkeep/proposal.ex` has only functions without a database, network, or clock. `new(source, rules, facts, now)`
  gives the rows, the questions for the model, "Missing in GitHub", and the items that are not on the board.
  `counts(source, rows)` gives the counts now and after the selected rows.
- The order of the rules is: status, stale, assignee, milestone, labels. `assignee` sees the status after the first two. Its
  row names the row that it needs. An item with an active run of Koba (`Koba.Work.active/0`) is never stale.
- Tests: `test/koba/upkeep/proposal_test.exs` for AC5, AC9, AC10, AC12, and AC17. `test/koba/upkeep/facts_test.exs` with a
  real small Git repository. `test/koba/upkeep/atode_test.exs` for AC18, with `test/support/atode_items.json`: number, kind,
  labels, and the milestone of the owner, and no title or text. The 14 closed issues and pull requests count as open there.

### 4. The model

- `lib/koba/upkeep/chooser.ex`: `ask(questions, rules, model)` sends 20 items in one request through `Koba.Model.run/4` in the
  lane `model`. The command has `--tools ""` and `--json-schema`, and the schema has only the values of the file and
  "I do not know". Koba checks each answer again. A text has at most 4,000 characters, and a reason at most 200.
- The names of `text_from` compare without case, and `dependabot` and `dependabot[bot]` are the same account.
- After an error or a wrong answer, the row has no value, and the preview still comes.
- Tests: `test/koba/upkeep/chooser_test.exs` for AC9 and AC13, with the false `claude` of `agent_fixture.ex`. They read the
  saved input: it does not have the text of another author.

### 5. The preview as a task

- `mix ecto.gen.migration create_board_previews`. Give the file the name `20261229090000_create_board_previews.exs`. It
  only makes new tables:
  - `board_previews`: repository, task run, state, rules, digest, counts, the lists of what is missing, and when and from
    where the owner accepted.
  - `board_rows`: the item, the field, the value before, the value after, the rule, sure, reason, mark, the row that it
    needs, the copy of the item, the state, and the state of "Take back".
  - `board_left_out`: repository, item, field, value, digest of the rules.
  - `board_rules`: the draft and the accepted rules of a repository without a file.
- `lib/koba/upkeep.ex` has the actions, and `upkeep/preview.ex`, `row.ex`, `left_out.ex`, and `own_rules.ex` the tables.
  `preview(run, task)` does the steps "Read the board" and "Make the preview", and replaces an open preview.
- `lib/koba/tasks.ex`: `boards/0`, and `all/0`, `steps/1`, `about/1`, `schedule_text/1`, `next/4`, `code/2`, and `source/1` know
  this kind. On a server, `all/0` does not have it.
- `lib/koba/tasks/server.ex` starts `Koba.Upkeep` for this kind. `free?/2` gets decision 6. The third step uses the way that
  exists for one step of a run that ended, so a queue, an error, and a restart already work.
- Tests: `test/koba/upkeep_test.exs` for AC1, AC4, and AC5. `test/koba/tasks_test.exs` for the list, and the server mode.

### 6. The page

- `lib/koba_web/live/board_live.ex` with `lib/koba_web/components/board_components.ex`, and the route in `router.ex`. It uses
  the SaladUI card, table, checkbox, badge, button, and alert that the other pages use. One card for the preview, with
  the counts, the rows by item, "Missing in GitHub", and "Left out", and one for the earlier runs.
- The selection stays in the page until the click. The form sends the ID of the preview, each selected row, and its value.
  When the owner takes out a row, the rows that need it go out too. The button says "Change 12 items on GitHub".
- Each event that writes needs `work.allowed?`. The first clause refuses all events on a server. The page gets
  `session["origin"]` for the history.
- `tasks_live.ex` gets the card "Boards". `task_live.ex` sends the ID of a board to its page. The link of a warning in
  `core_components.ex` must also use this address, because the ID has a `/`.
- Tests: `test/koba_web/live/board_live_test.exs` for the page of AC1, AC2, AC4, AC9, AC10, and AC12, with element IDs.
  `test/koba_web/no_work_test.exs` for AC20: add the path of the new route to `pages/1` and to the list of notices.

**After this change, look at the page with invented data. Until here, no code can write to GitHub.**

### 7. The run

- `lib/koba/upkeep/http.ex` gets `write/2`. `lib/koba/upkeep/writer.ex` is the only file with a `mutation` for this task. `set(item, field, value)` has one clause for
  each field, and none for the state of an item. It refuses a status of the end again.
- `Koba.Upkeep.accept(preview_id, rows, from)`, in one transaction: the preview must still be open, each value must exist, and
  then the rows are accepted and the others go to "Left out". A second click finds no open preview and changes nothing.
- `lib/koba/upkeep/run.ex`: `run/2` reads the names and IDs of milestones, labels, and statuses again. For each item, it
  reads the item, compares it with its copy plus the changes of this run, saves the row as "working", writes, reads the
  item again, and saves the result. A `Stale` row also compares the newest comment.
- A row whose needed row did not change is skipped. A closed item after a change stops the run.
- "Do the rest" takes the rows that are not changed. For a "working" row, the read comes first, and a value that is there
  means "changed". `Koba.Tasks.interrupt_open_runs/0` also marks an open run here as interrupted.
- `lib/koba/planner/tracker.ex`: only its text changes, because it is no longer the only module that writes.
- Tests: `test/koba/upkeep/run_test.exs` for AC2, AC3 (one case for each of the six fields), AC8 (no answer, a lost answer,
  the limit, and a restart), and AC11. One test reads the code: only `writer.ex` has `mutation`, and no name in it
  closes, deletes, or creates. `board_live_test.exs` for the clicks, two windows, and AC6 without the access of K17.
- `test/koba/upkeep/access_test.exs` for the rest of AC6: the routes, the tools of MCP, the command, and `AGENTS.md`.

### 8. Take back

- `Koba.Upkeep.take_back/2` and `Run.back/2`: the rows in the opposite order, with the same reads and the same stops. A field
  that does not have the value of Koba stays, and so does a closed item. Rows that are back do not go again.
- Tests: `test/koba/upkeep/run_test.exs` for AC7: an empty value for each field, a later change of a person, a second click,
  and a stop in the middle.

### 9. The schedule and the notification

- `lib/koba/tasks/server.ex`: `start_due/2` also takes boards with a time. `lib/koba/tasks/watch.ex` opens a warning of the
  new kind `preview`, and `Watcher.notify/2` shows it. The digest of the rows decides if they are the same as last time.
  The warning closes when the owner accepts, leaves out all, or the next preview is empty.
- Tests: `test/koba/upkeep/schedule_test.exs` for AC16, with a time in the message `:tick`.

### 10. The draft of the rules

- `lib/koba/upkeep/draft.ex` reads `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, and the Markdown files with `board` in their
  path from the default branch, at most 60,000 bytes. The model gets these and the counts of the values of now.
- `text_from` is always empty in a draft, and the page says why. A model must not decide whose text it can read.
- The page shows the draft as a text that the owner can change. "Accept the rules" checks it with `Rules.parse/2`, and needs
  the access of K17. When the file exists, Koba does not use these rules.
- Tests: `test/koba/upkeep/draft_test.exs` and `board_live_test.exs` for AC15. The false GitHub got no request that writes.

### 11. The texts and the proof

- `AGENTS.md` forbids "Change ... on GitHub", "Do the rest", "Take back", and "Accept the rules" for an agent without the yes of
  the owner. This is a control file, and it is in the plan because AC6 needs it.
- `README.md`, `CHANGELOG.md`, the state in both lists of specs, and `docs/specs/k7-workspace-file.md` for the new field.
- `evidence/k44/NOTES.md`, and `evidence/k44/atode.md` with the 45 values and each difference for AC19.
- `mix precommit`, the browser, and then `mise run verify`.

## The evidence of each criterion

| Criterion | File with the identifier |
|---|---|
| K44-AC1, AC4, AC5 | `test/koba/upkeep_test.exs` |
| K44-AC2, AC3, AC7, AC8, AC11 | `test/koba/upkeep/run_test.exs` |
| K44-AC6 | `test/koba/upkeep/access_test.exs` |
| K44-AC9, AC10, AC12, AC17 | `test/koba/upkeep/proposal_test.exs` |
| K44-AC13 | `test/koba/upkeep/chooser_test.exs` |
| K44-AC14 | `test/koba/upkeep/rules_test.exs` |
| K44-AC15 | `test/koba/upkeep/draft_test.exs` |
| K44-AC16 | `test/koba/upkeep/schedule_test.exs` |
| K44-AC18 | `test/koba/upkeep/atode_test.exs` |
| K44-AC19 | By hand: `evidence/k44/atode.md` |
| K44-AC20 | `test/koba_web/no_work_test.exs` |

## The proof by hand

- **The browser.** Use an own `HOME`, `PORT`, `DATABASE_URL`, `KOBA_WORKSPACE`, `KOBA_CONFIG`, and `KOBA_SESSION_PREFIX=test-`,
  and the false GitHub. The token is an invented text. Look at the values before the start. Never use port 4150,
  `koba_dev`, or `~/.koba`. Stop only the processes of this look.
- Pictures at 1280 and 375 pixels: the preview, a run that stopped, and the draft. Also press the buttons with the keyboard.
- **AC19.** A script outside the repository reads the 45 items, takes out their milestones, and calls the real
  `Proposal` and `Chooser` with a rules file for Atode. It must not load `writer.ex`. The rules file is in the evidence, and
  not in Atode. Write the `about` texts from the descriptions of the milestones, and not from the 45 answers.
- When a value differs, name it. Do not change the rules until all 45 fit, because this proves nothing. The owner decides.

## Risks

| Risk | What shows it |
|---|---|
| A write to the real GitHub during the build | Before change 7 no code can write. In tests, a request without the false GitHub is an error |
| GitHub answers with status 200 and an error | `source_test.exs` and `run_test.exs` have the real forms of these errors |
| Koba takes its own change for one of a person | AC8 and a test with three rows for one item |
| The ID of a status changes after the preview | The run reads the IDs again. A test changes them |
| Atode does not give 45 of 45 with the real model | The evidence names each difference, and Koba asks the owner |
| The token of Koba cannot write a milestone | Not tested. The first run of the owner shows it. The run then stops, and the page names the missing right |
| The page is slow with 200 rows | Look at the page with 200 invented rows |
| The change is large | The order permits a stop after change 6 or 8, but the owner gets one delivery |
