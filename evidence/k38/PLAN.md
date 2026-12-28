# K38: plan

Spec: [K38](../../docs/specs/k38-open-the-tab-of-a-step.md). Release: `v0.27.1`. Each change starts with its tests, which
must fail first. The name of a test has its identifier, for example `K38-AC2`. There is no migration, no new package, and
no new setting.

## Before the build

- `deps/` and `_build/` are there from step 2. Run `mise run checks:setup` if one is missing.
- Do not change `Dockerfile`, `deploy/`, `docs/server.md`, `lib/koba/config.ex`, or `lib/koba/workspace.ex` (#58).

## The changes, in order

### 1. The false programs

- `test/support/agent_fixture.ex`: the false `rex` gets three cases. Their files are in the folder of the test:
  - `block focus`: with `focus.error`, it prints this text and gives the status 1. Without the file, it gives 0 as today.
  - `window ls`: it waits while `slow` is there, for a server that does not answer yet. Without `windows.json` it fails,
    as today.
  - `session.select` (the command starts with `-C`): with `select.error`, it prints this text and gives the status 1.
- The false `open` also writes `open ...` to `rex.log`, so that one file has the order of all commands. `open.log` stays.
- Test: `test/koba/work_test.exs` and `test/koba/runner_test.exs` stay green without a change of an old test.

### 2. Which tab

- `lib/koba/work/attempts.ex`: `tab(attempts, step \\ nil)` gives the try with the highest `position` that has a `window`
  and a `block`, or nil. With a step, only the tries of this step count. An `old` try counts too (decision 1). An open try
  is always the newest one, so this one rule is enough.
- `lib/koba/work/story.ex`: each step gets `tab`, and the story gets `tab`. Both are `{label, attempt}` or nil. The label
  comes from `Attempts.label/2`. The story asks Rex nothing.
- Tests: `test/koba/attempts_test.exs`: a second try, a correction, an open try without a tab, an `old` try, and no tab.
  They are a part of AC2 and AC3.

### 3. The commands of Rex

- `lib/koba/work/rex.ex`: `show(run, block \\ nil)`. The order is `client ls`, `block focus -s SESSION BLOCK`,
  `session.select`, and then `front/0`. It gives `:ok`, `:closed`, or `{:error, text}`. Without a block it does the same as
  today, for an agent without steps.
- The errors of the focus:
  1. `session target ... not found` gives the error "The Rex session of this ticket is closed." Nothing more runs.
  2. Another text with `not found` means a closed tab. The select and the front go on, and the result is `:closed`.
  3. Each other text is an error with this text. Nothing more runs.
- With a block, the select has rule 1 too. A session can close between the two commands.
- `open_tabs(run)`: `{:ok, windows}` with the identifiers from `window ls -s SESSION --json`, or `:unknown`. `find_tab/2`
  uses the same private read.
- Tests: `test/koba/rex_tabs_test.exs` (new) for AC6, AC7, AC8, and AC11. It compares the complete list of new lines in
  `rex.log`, so an additional command fails the test. `K17-AC5` in `work_test.exs` stays as it is.

### 4. The click

- `lib/koba_web/work_hook.ex`: `work-show` stays the only event. A run with `mode: "steps"` goes to a new function that
  reads the tries, finds the tab with `Attempts.tab/2`, and calls `Rex.show/2`. `step` is optional.
- `step` is good only as `~r/\A\d{1,2}\z/`. A wrong text and a step without a tab give "This step has no tab in Rex." before
  a command starts.
- The two good texts are in decision 6. `:closed` is a message, not an error. A good click also removes an old error.
- The first clause for `allowed?: false` already refuses this event. Do not put a new clause before it.
- Tests: `test/koba_web/live/rex_tabs_live_test.exs` (new) for AC1, AC2, AC3, AC9, and AC14.

### 5. The read of the open tabs

- `lib/koba_web/work_hook.ex`: `@work` gets `tabs`, which is nil or `%{key, ref, open, closed}`.
  - `key` is the ID of the run, its session, the windows of the newest saved tab of each step, and if the run ended.
  - `load_runs/2` compares the key. A new key starts one read in `Koba.Work.Programs`, as `load_servers/1` does. The key is
    saved at the start of the read, so an error of Rex causes no second read for the same key.
  - A read starts only with a connected page, `allowed?`, `place: "rex"`, `mode: "steps"`, a session, and a saved tab.
  - The answer is the message `{:work_tabs, ref, result}`. An answer with an old `ref` does not count.
  - With a new key of the same run and session, the last answer stays until the new one comes. `:unknown` removes all
    buttons of the steps.
- After a click, a new read starts with a new `ref`. After `:closed`, the block of this try goes to `closed` at once. So the
  button goes away also when Rex still has the other half of a split tab.
- When this removes the button that had the focus, the focus goes to the main button.
- Tests: `test/koba_web/live/rex_tabs_live_test.exs` for AC7 (the button goes away) and AC12. For AC12, the page opens
  while `slow` is there. Then ten changes of `events` leave one `window ls` in `rex.log`, and a new tab makes the second one.
  Use `:sys.get_state(view.pid)` and `wait_until/1`, and no sleep.

### 6. The buttons

- `lib/koba_web/components/work_components.ex`: `terminal/1` gets the attribute `app?`. Its default is the condition of
  today, so an agent without steps and the question of a terminal do not change. "Show the terminal" keeps its condition.
  The main button gets the ID `open-in-rex`.
- `lib/koba_web/components/story_components.ex`:
  - The card calls `terminal/1` also without `run.block`. "Show the terminal" still needs the block. `app?` is true for a run
    on Rex with a session and `story.tab`. This is not true while the terminal asks, because the question has the button.
  - The state is a `SaladUI` button (`variant="link"`) only for the open try with a tab and the state `starting` or
    `working`. Its label starts with the text that is visible: "works now, open 14 Automated tests in the Rex app".
  - The small button is a `SaladUI` button (`variant="ghost"`, `size="icon"`) with `lucide-app-window`, the ID
    `run-step-14-tab`, and the label "Open 14 Automated tests in the Rex app". It is there only when `tabs.open` has the
    window of `step.tab`, and `tabs.closed` does not have its block.
  - All buttons need `work.allowed?`.
- Tests: `test/koba_web/live/rex_tabs_live_test.exs` for AC2, AC3, AC4, AC5, and AC13 (an unknown person sends each
  event). `test/koba_web/no_work_test.exs` for AC13 in the server mode: a run on Rex with an open tab, no button, and no start
  of a program. Use a new test there, because the run of the other tests must stay `asks`.
- `K17-AC2 K17-AC5` in `agents_live_test.exs` and `K23-AC46` in `story_live_test.exs` stay green.

### 7. Koba does not move the view

- No code. `test/koba/runner_test.exs` for AC10: the next step and a second try, in the open session. Each `window new` has
  `--focus=false`. No `block focus`, no `session.select`, and no `open` is in `rex.log`.
- `test/koba_web/live/rex_tabs_live_test.exs` has the same rule for an open page: a new saved tab causes only `window ls`.

### 8. The proof

- `CHANGELOG.md`: one line under `## [Unreleased]`, in "Fixed".
- `mix precommit`, the browser, and then `mise run verify`.
- `evidence/k38/NOTES.md` has the text `K38-AC15`, the commands, the results, and what is not tested.

## The evidence of each criterion

Give each line in the handoff of step 7 with its identifier as `criterion` and its file as `test`.

| Criterion | File with the identifier |
|---|---|
| K38-AC1, AC2, AC3, AC4, AC5, AC9, AC12, AC14 | `test/koba_web/live/rex_tabs_live_test.exs` |
| K38-AC6, AC7, AC8, AC11 | `test/koba/rex_tabs_test.exs` |
| K38-AC10 | `test/koba/runner_test.exs` |
| K38-AC13 | `test/koba_web/no_work_test.exs` |
| K38-AC15 | `evidence/k38/NOTES.md` |

- Write each identifier in full in its file, for example `K38-AC7`, and not only `AC7`. The gate looks for the full text.
- AC7, AC8, and AC11 also have a part in the page: the button that goes away, the error, and the name of the tab. These tests
  are in `rex_tabs_live_test.exs` with the same identifiers.

## The look in a browser

- A temporary script outside the repository starts Koba with an own `HOME`, `PORT`, `DATABASE_URL`, `KOBA_WORKSPACE`,
  `KOBA_CONFIG`, and `KOBA_SESSION_PREFIX=test-`. False `rex` and `open` programs come first in `PATH`. Look at the values
  before the start, and check that `rex` is the false one.
- Never use port 4150, `koba_dev`, `~/.koba`, or a real session of Rex. Stop only the processes of this look.
- Look at a run at step 16 with two tries, and at the closed tab. Press each kind of button with Tab and Enter. At each
  width, `scrollWidth` of the page is not more than `clientWidth`. The console has no error.
- Pictures: `ticket-1280.png`, `ticket-375.png`, `closed-tab-1280.png`, and `closed-tab-375.png`.

## Risks

| Risk | What shows it |
|---|---|
| The real text for a closed tab has no `not found` | The page then shows the error of Rex and selects nothing. The tests cannot show this. The owner sees it at the first click on a closed tab, and the notes must say so |
| Koba selects a session after another error | AC8 compares all commands |
| An old answer of Rex replaces a newer one | A test sends an answer with an old `ref` |
| A read starts on the server or before the connection | AC13 in `no_work_test.exs`, with the false programs that write each start |
| Each event of an agent asks Rex | AC12 counts the reads |
| A conflict with #58 in `README.md` and `docs/specs/README.md` | Keep both rows. The next free number stays K39 |
