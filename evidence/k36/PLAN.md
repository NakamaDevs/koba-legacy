# K36: plan

Spec: [K36](../../docs/specs/k36-sign-in-to-the-server.md). Each change starts with its tests, which must fail first. The
name of a test has its identifier, for example `K36-AC2`. All names, accounts, and keys are invented.

## Before the build

- Rebase on `origin/main`. It has the code of #67, but no release of it on 2026-12-28. Small conflicts are possible in
  `CHANGELOG.md`, `README.md`, and `docs/specs/README.md`. Keep the rows of K35 and K36, and "The next free number is K37".
- `deps/` is empty here, so run `mise run checks:setup`.
- Do not push before #67 has its release. Rebase again before the long proof.

## The changes, in order

### 1. The settings

- `mix.exs` gets `{:assent, "== 0.4.0"}`. `mix.lock` gets only this package.
- `lib/koba/server_mode.ex`: `read/2` gets the environment and the kind of the build, and gives `{:ok, nil}`,
  `{:ok, settings}`, or `{:error, text}`. `settings/0`, `on?/0`, `host/0`, `origin/0`, and `text/0` (decision 25) are for
  the other modules. `inspect` of the settings hides the secret and the subject.
- `config/config.exs` saves the kind of the build. `Koba.Application.start/2` calls `read/2` before the first process, so
  no port opens after an error. A command such as `mix ecto.migrate` does not need the settings.
- `config/runtime.exs`: no default for `PHX_HOST`, and `check_origin` has only `https://PHX_HOST`.
- Tests: `test/koba/server_mode_test.exs`, for AC11: a table of missing, empty, and wrong values, and each kind of build.
  One test starts the real program with `KOBA_SERVER=true` in the build of the tests, and finds no open port.

### 2. No program

- `lib/koba/program.ex` is the only file that can call `System.cmd` and `Port.open`. In the server mode, `cmd/3` and
  `open/2` raise an error with the text of decision 25.
- `Koba.Command.run/2` keeps its form: it gives this text and the status 126. `setup.ex`, `tasks/lanes.ex`,
  `sessions/git.ex`, `cleanup/disk.ex`, `workspace/local.ex`, and `github/token.ex` use `Koba.Program`.
- `Koba.GitHub.Token.read/0` does not ask `gh` on the server. `Koba.GitHub.Client` gives a missing token as
  `{:error, text}`, so the process of the reads does not end.
- Tests: `test/koba/program_start_test.exs`, for AC16. It reads all files in `lib/` as code, and each call of
  `System.cmd`, `System.shell`, `Port.open`, `:os.cmd`, or `:erlang.open_port` outside `program.ex` fails it.

### 3. The processes

- `Koba.Application.children/2` gets the mode. The server has no `Koba.Api.Key`, tasks, watcher, `Koba.Work.Server`,
  clean-up, catalog, or sessions. It keeps `Koba.Work.Programs`, because `Observer.Once` needs it.
- `Koba.Workspace.observe` scans no folder there. `Koba.Tasks.all/0` has only the reads that work there.
- Tests: `test/koba/application_test.exs` keeps its present lists and gets the list of the server.
  `test/koba/workspace_test.exs` and `test/koba/tasks_test.exs` for the reads.

### 4. The sessions and the list

- `mix ecto.gen.migration create_sign_ins` makes two new tables, and changes no other one. Give the file the name
  `20261228120000_create_sign_ins.exs`, because the handoff names it:
  - `sign_in_sessions`: `id_hash` (unique), `settings_hash`, `ends_at`.
  - `sign_ins`: `start_hash` (unique), `result`, `at`.
- `lib/koba/sign_in.ex`: `open/1`, `find/2`, `close/1`, `claim/2`, `finish/2`, and `list/0`. A function with a time limit
  gets the time as an argument. The schemas are `sign_in/session.ex` and `sign_in/try.ex`.
- `claim/2` adds the row of the try before the first request to the provider. The unique `start_hash` makes one start good
  for one answer, also for two requests at the same time and after a new start of Koba.
- The clean-up of the list keeps the newest 100 good ones and 100 other ones, and each row of the last 10 minutes. The
  page shows only 100 and 100.
- Tests: `test/koba/sign_in_test.exs`, for AC8, AC10, the one use of AC6, and the hashes of AC18.

### 5. The provider

- `lib/koba/sign_in/provider.ex` calls `Assent.Strategy.OIDC` with the options of decision 11 and `id_token_ttl_seconds`
  of 600. It reads the configuration of the provider itself, and gives it to `assent`.
- **`assent` compares the issuer of the token only with this configuration.** So Koba first compares the configuration
  with `KOBA_OPENID_ISSUER`. The addresses in it have the rule for `https://` of decision 2.
- `lib/koba/sign_in/http.ex` is the adapter: `Req` without a retry and a redirect, at most 1,000,000 bytes, and 5 s for the
  complete answer. The limit of `Req` is only for each part of an answer, so a slow answer needs this second limit.
- The result is only `:owner`, `:no_access`, `:refused`, or `:no_answer`. No text of `assent` leaves this module, because it
  can have a value of the token.
- Tests: `test/support/provider_fixture.ex` is a small server with real RSA keys, and it can give each wrong answer.
  `test/koba/sign_in/provider_test.exs` for AC5, AC6, and AC9, with a table of the wrong answers.

### 6. The check before all others

- `lib/koba_web/guard.ex` has the table of decision 6. `KobaWeb.Endpoint.call/2` calls it before
  `KobaWeb.ComputerAccess`. Without the server mode it changes nothing.
- It also has the rule for `Origin` of decision 9, sets `no-store`, and puts the session in `conn.private`. It refuses a
  wrong `Origin` for each request that is not a `GET`, also for a form.
- `KobaWeb.Access` gives `may_act: false` and the origin `server` there, so `KobaWeb.TranscriptAccess` refuses it, also
  with `KOBA_TRANSCRIPT_ACCESS=person`.
- `KobaWeb.Api` asks for the session of the guard there, and not for the address and the key.
- `lib/koba_web/signed_in.ex` is the first `on_mount` of each group in the router. It finds the session again, and sets a
  timer for its end. At the end or after "Sign out", the page goes to `/sign-in`. Half a second later, the message
  `disconnect` closes the connection by its `live_socket_id`, also when a page does not answer.
- Tests: `test/support/server_fixture.ex` sets the mode and makes a session. `test/koba_web/guard_test.exs` for AC1, AC2,
  AC13, and AC15. It reads `KobaWeb.Router.__routes__/0` and the sockets of the endpoint, and it checks that each live
  route has `KobaWeb.SignedIn`. `test/koba_web/signed_in_test.exs` for AC7 and AC8, with real connections.

### 7. The sign-in and its pages

- `lib/koba_web/controllers/sign_in_controller.ex` and `sign_in_html.ex`: `GET /sign-in`, `POST /sign-in`,
  `GET /sign-in/callback`, and `POST /sign-out`, with the SaladUI card, button, and alert. The routes have `log: false`.
- The start is in an encrypted cookie for 10 minutes: `__Host-koba-start` with the `state`, the `nonce`, the verifier, the
  page, and the time. The return deletes it. A return without it or with a wrong `state` never goes to `assent`.
- `lib/koba_web/return_path.ex` has the rule of decision 15.
- `lib/koba_web/live/sign_ins_live.ex` (`/sign-ins`). `Layouts.app` has "Sign-ins" and "Sign out" only in the server mode.
- `lib/koba_web/server_only.ex` raises `Phoenix.Router.NoRouteError` on one computer, so these addresses give 404.
- The controller catches each error and writes only its kind to the log.
- Tests: `test/koba_web/controllers/sign_in_controller_test.exs` for AC3, AC4, AC5, AC6, AC9, AC12, and AC18.
  `test/koba_web/live/sign_ins_live_test.exs` for AC10.

### 8. The connector

- `KobaWeb.ComputerAccess` accepts `PHX_HOST` and the headers of a proxy only in the server mode. An `Origin` stays refused.
- Tests: `test/koba_web/computer_access_test.exs` for AC14, with the raw requests and a connector through a small proxy
  with HTTPS. `computer_socket_test.exs` does not change.

### 9. The pages and the actions

- `Koba.Api.Act` gives `no_work_here` before all else for start, stop, and answer. The API and MCP both use it.
- `KobaWeb.WorkHook` gets `computers?` and `server?`. `computers_live.ex` and `computer_live.ex` ask `computers?`. On one
  computer it has the value of `allowed?`.
- **`tasks_live.ex` and `task_live.ex` do not check a right today.** On the server, each of their events that changes
  something is refused. On one computer they stay as they are.
- One component, `no_work_here`, shows the text on the pages of decision 26. The refused events use the same text.
  "This computer" on the page Computers says that it is the server. The page for `/sessions` has its own text.
- Tests: `test/koba_web/no_work_test.exs`, for AC16 and AC17. It finds the names of the events in the code of each page,
  sends each one, and calls each action of the API and MCP. False programs come first in `PATH` and write each start.

### 10. The texts and the proof

- `README.md`, `CHANGELOG.md`, and the state in the spec. `test/koba/server_docs_test.exs` for AC19. The text for one
  computer that `connector_docs_test.exs` needs stays.
- `evidence/k36/NOTES.md`: the build for production behind Caddy with HTTPS, the invented provider, and a real connector
  process, for AC3, AC7, AC11, AC14, and AC16. Also `http://` goes to `https://`, and `/health` does not.
- The pages in a real browser at 1280 and 375 pixels, as `sign-in`, `no-access`, `no-answer`, `sign-ins`, and `tasks`, each
  with `-1280.png` and `-375.png`.
- `mix precommit`, the rebase, and `mise run verify`.

## Rules for the proof

- Use an own `HOME`, `PORT`, `DATABASE_URL`, `KOBA_WORKSPACE`, `KOBA_CONFIG`, and `KOBA_SESSION_PREFIX=test-`. Look at the
  values before the start. Never use port 4150, `koba_dev`, `~/.koba`, or a real Rex session.
- `mix koba.connector` accepts only certificates that this computer trusts. Do not add one to the computer. A script starts
  `Koba.Connector` with the option `:cacerts`.
- The certificates, the keys, and the script stay outside the repository. Stop only the processes of this proof.
- Tests that set the server mode are `async: false`, because the setting is for the complete program.

## Risks

| Risk | What shows it |
|---|---|
| A socket or the API gets a request before the check | AC1 goes to each socket and each route of the program |
| An open page gets data after "Sign out" | AC7 sends a change after it, with a page that does not answer |
| A log has the code of the address or the token of an error | AC18 at the level debug, with an error in the process |
| `Plug.SSL` sends the health check to HTTPS | The proof with the build for production |
| A page calls a process that the server does not have | AC16 opens each page with the processes of the server |
| The new wrapper changes a program on one computer | AC12: the present tests pass without a change |
