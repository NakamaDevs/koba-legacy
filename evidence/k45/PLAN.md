# K45: plan

Spec: [K45](../../docs/specs/k45-see-what-jido-does.md). Release: `v0.32.0`. Each change starts with its tests, which must
fail first. The name of a test has its identifier, for example `K45-AC2`. There is no migration. All data is invented.

## Before the build

- `deps/` is not here. **Read the code of Studio first,** then run `mise run checks:setup`: `mix deps.get` already runs the
  `mix.exs` of a new package. Read `lib/`, `priv/`, and `mix.exs` of the commit on GitHub, and not `lib_old/`. Look for a
  start of a program, a request to the network, a write to a file or a database, `eval`, and an address of another site in
  the scripts and styles. Write what you found in `evidence/k45/NOTES.md`.
- Stop condition: if the commit does not compile with the packages of Koba, do not change Jido or Phoenix. Decision 2 has
  the second choice, `e92a34e`, from 2026-12-31.

## Facts of the code that the build needs

- `Jido.AgentServer.call/3` makes the turn ID itself. A good or failed turn gives it back. After a timeout, only the event
  `[:jido, :agent_server, :turn, :start]` has it, together with the `signal_id`. Koba knows `signal.id` before the call.
- A turn that the database refused has the stage `evaluate`, as each other failed turn. So the stage does not say that the
  database is the cause. The event `[:jido, :persistence, :operation, :stop]` says it.
- `Jido.create_agent/3` is a `compare_and_swap` without a `persistence_reason` in its event. The save of a turn has the
  reason `commit`. So `conflict` without a reason means "Already there", and `conflict` with `commit` is a failure.
- Reading an agent also gives a persistence event, with the operation `load`. It is not a save.
- The `if` of a router reads both of its branches, so `import JidoStudio.Router` in an `if` breaks the build for
  production, which does not have the package.
- A move between pages of the same `live_session` makes no new request, so a plug does not see it.

## The changes, in order

### 1. The package and the time of an idle agent

- `mix.exs`: `{:jido_studio, github: "agentjido/jido_studio", ref: "63e2effd11ca226f0e01eddfcb90d909efab6d01",
  only: [:dev, :test, :local]}`. `mix.lock` gets only this package. No other version changes.
- `config/config.exs`: `config :koba, Koba.Jido, activation: [idle_residency_timeout: ...]`, with 1 hour, and with
  5 minutes when `config_env()` is `:prod`. `Koba.Jido.idle_minutes/0` in `lib/koba/jido.ex` reads this setting.
- Tests: `test/koba/studio_package_test.exs` (new).
  - AC12: the full commit is in `mix.exs` and `mix.lock`, and Jido is `3.0.0-beta.3`.
  - AC7, first half: the package is only for `:dev`, `:test`, and `:local`, and never for `:prod`.
  - AC11: `Config.Reader.read!/2` of the real file gives 1 hour for `:dev`, `:test`, and `:local`, and 5 minutes for
    `:prod`. The running `Koba.Jido` accepts the setting.
- Check at once: `MIX_ENV=test mix compile --warnings-as-errors`, and
  `MIX_ENV=prod mix do deps.get --only prod --check-locked + compile` in a copy in the scratch folder. Also build the
  release of the owner in a copy, with `MIX_ENV=local` and the commands of `scripts/local.pl`, and start it.

### 2. What Koba remembers

- `lib/koba/tickets/activity.ex` (new): the process `Koba.Tickets.Activity`. It keeps the failures and the numbers in
  memory.
  - `init` removes an old handler, and then attaches one handler to the events of `Jido.Telemetry.metrics/0` for turns and
    saves, and to the start of a turn. `terminate` removes it. The handler runs in the process of the agent, so it only sends a
    message. It takes only the names, the status, and the times that it needs.
  - Turns: the event `turn.stop`. A status other than `ok` is a failure. Saves: `compare_and_swap`, `stop` and
    `exception`. A `conflict` without a reason adds one to "Already there" and to nothing else. Each group has its number,
    failures, sum, and longest time. The average is the sum divided by the number.
  - `failed(failure)` is a cast, so it does nothing on a server, where this process does not run. It cannot stop a save.
  - A failure is `%{id, at, repository, number, kind, type, code, turn_id}`. `kind`, `type`, and `code` are atoms. The
    error itself never comes into this process.
  - It keeps the open turns by `signal_id`. A failure after a timeout gets its turn from there, also when the turn starts
    later. It keeps the newest 100 failures.
  - `read/0` gives everything for the page. `subscribe/0` and `:jido_changed` use `Koba.PubSub`.
- `lib/koba/application.ex`: `children(true)` starts it after `Koba.PubSub` and before the endpoint. `server/0` does not
  start it.
- Tests: `test/koba/tickets/activity_test.exs` (new, not async).
  - AC9: events with known times for the exact average and longest time, and then two good saves and one failed save with
    the real Jido.
  - AC10: a second save of the same ticket. A `conflict` with `commit` is a failure.
  - AC13, first half: 101 failures.
  - After a stop, no handler is there. After a crash and a new start, exactly one is there.
  - `test/koba/application_test.exs`: its place for the local Koba, and that a server does not have it.

### 3. Why a save failed

- `lib/koba/tickets/store.ex`: `save/4` gets the wait as its last argument, with 40 seconds as the default, so that a test
  does not wait. Each step of the `with` keeps its name for the reason:

  | Step that failed | Kind |
  |---|---|
  | `compare_and_swap` failed in the database, at the creation or in the turn | `database` |
  | address, creation, activation, or `await_ready` | `not_started` |
  | `observed_signal`, or a turn whose error has the type `validation_error` | `refused` |
  | An exit with `:timeout` in the turn, after the full wait of Koba | `no_answer` |
  | Another timeout, after a shorter limit of Jido | `late` |
  | Everything else in the turn. A crash of another step has the kind of this step | `other` |

  `Activity` knows the first line from the last save event of this agent, so it decides between this line and the others.
- The function gives the same answer as today. For an exit, it records the failure and then raises the same exit with
  `:erlang.raise/3` and the old stack. An answer never gets the name of the step.
- The type is `Jido.Error.type/1`, and the code is `Jido.Error.code/1`. Do not call `Exception.message/1` or `inspect/1`.
- Tests: `test/koba/tickets/store_failures_test.exs` (new, not async).
  - AC3: save without a running `Koba.Jido`, a ticket that is not a map, a trigger in the test database that refuses an
    `UPDATE` or an `INSERT` of `jido_persistence_records`, and an agent that `:sys.suspend/1` stops, with a wait of 100 ms.
    Compare each answer and exit with the one of the old code. Write these expected values before you change the function.
  - AC4, first half: the trigger raises a text with an invented title, password, and address. `inspect` of the complete
    state of `Activity` has none of them.
  - The old tests in `ticket_agent_test.exs` stay green without a change.

### 4. The page /jido

- `lib/koba_web/local_only.ex` (new): the opposite of `KobaWeb.ServerOnly`. In the server mode, it raises
  `Phoenix.Router.NoRouteError`, which gives the status 404. `KobaWeb.Guard` comes earlier, so a visitor without a session
  still goes to the sign-in.
- `lib/koba_web/router.ex`: a pipeline `:local`, and `/jido` in a `live_session` of its own with `SignedIn` and `WorkHook`.
  With the group of `/tickets`, a move from another page would pass the plug.
- `lib/koba_web/live/jido_live.ex` (new): `KobaWeb.JidoLive`.
  - The link "Open Jido Studio" and the link of a turn use `href`, not `navigate`. The path of an agent is encoded with
    `URI.encode(id, &URI.char_unreserved?/1)`, because `example/repo#7` has `/` and `#`.
  - Two cards with the numbers, "Already there", the limit of an idle agent, and the list of the failures. Use `card`,
    `badge`, and `button` of SaladUI. Each failure is a row that wraps at 375 pixels, not a wide table. It has a text for
    "no failure yet", and it says that a restart empties the page.
  - The five sentences of decision 9 are here, each with the type and the code. The time in the fourth one comes from
    `Store`.
  - The failures are a stream. `KobaWeb.Refresh` limits the loads, because one read of a repository can save hundreds of
    tickets. The page has no event that changes something.
- `lib/koba_web/components/layouts.ex`: "Jido" after "Sessions", only without the server mode.
- Tests: `test/koba_web/live/jido_live_test.exs` (new) for AC2, AC3, AC4, AC9, AC10, AC11, and AC13, with the
  second halves that need the page. `test/koba_web/no_work_test.exs`: `pages/1` leaves `JidoLive` out, because it has the
  status 404 there.

### 5. Studio

- `lib/koba_web/studio_routes.ex` (new): the macro `studio/0`. In a build for production, it gives nothing. In the others,
  it gives `JidoStudio.Router.jido_studio "/studio", jido: Koba.Jido, on_mount: [KobaWeb.SignedIn]`. It looks at the
  setting `:build`, and not if the package is there. So a missing package stops the build and hides nothing.
- `lib/koba_web/router.ex` calls it in a scope with `[:local, :browser]`. Do not set `showcase`, an access level, or a
  signal action. Read-only is the default of Studio, and a test proves it.
- Tests: `test/koba_web/studio_test.exs` (new, not async).
  - AC1: save a ticket, open the list, the agent, and its turns. Use `render_async`.
  - AC2: a failed save. The link of `/jido` opens this turn, and Studio shows "Failed".
  - AC4: none of the three invented texts is on the pages of Studio.
  - AC5: no element has `send_signal`. The event sent by hand changes no revision of the agent. `/studio/components`
    has the status 404.
- Tests: `test/koba_web/jido_access_test.exs` (new, not async).
  - AC6: the server mode, with and without a session, for `/jido`, `/studio`, `/studio/agents`, one agent, and its
    turns. The menu has no link.
  - AC8: this computer, a person of Tailscale, a device without a person, and a foreign name. Each gets the same
    status as for `/tickets`.

### 6. The images

- `scripts/server/images.sh`: one check, `K45-AC7`, that the list of the files of `app` has no `jido_studio`.
- `Dockerfile` does not change. `mix deps.get --only prod --check-locked` must pass with the new line in `mix.lock`.
- Run `mise run verify:server`. It builds for two platforms and can take many minutes. It proves that both images start.

### 7. The end

- `CHANGELOG.md`: one line under `## [Unreleased]`, in "Added". `README.md`: how to open the page, and that it is only on
  your computer. The state in the spec and in `docs/specs/README.md` changes with the release.
- `mix precommit`, the look in a browser, and then `mise run verify`.
- `scripts/test_times.txt` gets a line only for a new test file that needs more than 3 seconds.

## The evidence of each criterion

Write each identifier in full in its file. The gate looks for the full text.

| Criterion | Evidence |
|---|---|
| K45-AC1, AC5 | `test/koba_web/studio_test.exs` |
| K45-AC2, AC4 | `test/koba_web/studio_test.exs`, and a part in `jido_live_test.exs` |
| K45-AC3 | `test/koba/tickets/store_failures_test.exs`, and the texts in `jido_live_test.exs` |
| K45-AC6, AC8 | `test/koba_web/jido_access_test.exs` |
| K45-AC7 | The command `mise run verify:server`, a part in `test/koba/studio_package_test.exs`, and the start of the release of the kind `local` in `evidence/k45/NOTES.md` |
| K45-AC9, AC10, AC13 | `test/koba_web/live/jido_live_test.exs`, and a part in `activity_test.exs` |
| K45-AC11, AC12 | `test/koba/studio_package_test.exs`, and `evidence/k45/NOTES.md` for the look at the code |
| K45-AC14 | Checked by hand, with the pictures and `evidence/k45/NOTES.md`. The owner accepts it one time |

## The look in a browser

- A temporary script outside the repository starts Koba with an own `HOME`, `PORT`, database, `KOBA_WORKSPACE`,
  `KOBA_CONFIG`, and `KOBA_SESSION_PREFIX=test-`, and without `GITHUB_TOKEN` and `LINEAR_API_KEY`. False `gh`, `rex`, and
  `open` programs come first in `PATH`. Check these values before the start.
- Never use port 4150, `koba_dev`, or `~/.koba`. Stop only the processes of this look.
- Save invented tickets with `Store.save`, and make one failed turn with the trigger of change 3.
- At 1280 and 375 pixels: `/jido`, the agents, one agent, and the failed turn, so 8 pictures. Look at `scrollWidth`, at the
  console, and at the theme: Studio has its own button. Go from the menu to Studio, and back with the browser.
- A page of Studio that is not readable at 375 pixels is a failure of AC14. Say it, and do not change the package.

## Risks

| Risk | What shows it |
|---|---|
| Studio does not compile with the packages of Koba | Change 1 is first, and has a stop condition |
| The new code changes the answer of a save, and the read of the tickets stops | AC3 compares each answer and exit |
| The handler has an error. The telemetry package then removes it, and the numbers stop | The handler only sends a message, and AC9 uses the real Jido |
| The build for production needs the package | The check at the end of change 1, and `mise run verify:server` |
| The styles of Koba and Studio mix | Only the look in a browser |
| More agents stay in memory for 1 hour | Only changed tickets start an agent. No test measures the memory, so the notes must say so |
| Conflicts with other branches in `router.ex`, `layouts.ex`, `CHANGELOG.md`, and `docs/specs/README.md` | Rebase before the final `mise run verify`, and keep the rows of the others |
