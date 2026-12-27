# K34, part 1: plan

Spec: [K34](../../docs/specs/k34-many-computers.md). Each change starts with its tests, which must fail first. The name
of a test has its identifier, for example `K34-AC2`. All data is invented.

## Before the build

Rebase on `origin/main`. On 2026-12-27 it is `bfa91aa`, one commit of documents after the base of this branch. That
commit also changes `docs/specs/README.md`, so a small conflict is possible: keep its two releases, the row of K34, and
"The next free number is K35". Rebase again before the long proof.

## The changes, in order

### 1. The tables and the code

- `mix ecto.gen.migration create_computers` makes three tables:
  - `computers`: `name` (unique without upper and lower case), `key_hash` (unique), `last_seen_at`.
  - `computer_states`: one row for each computer, with `version`, `rex`, `clones`, and `read_at`. The end of a computer
    deletes it.
  - `computer_codes`: at most one row, with `name`, `code_hash`, and `expires_at`.
- `lib/koba/computers.ex`: `list/0`, `get/1`, `new_code/2`, `add/3`, `by_key/1`, `remove/1`, `save_state/2`,
  `save_folder/2`, `subscribe/0`. The functions with a time limit get the time as an argument.
- `lib/koba/computers/computer.ex`, `state.ex`, and `code.ex` are the schemas.
- `add/3` deletes the code with one `delete_all` on its hash and its time, and adds the computer in the same transaction
  only when the count is 1. Two connectors cannot both get 1.
- Test: `test/koba/computers_test.exs`, for AC2 (two at the same time, used, 10 minutes, older code), AC3 (only hashes in
  each table), and AC4 (no key and no state after the removal).

### 2. The messages of both sides

- `lib/koba/computers/message.ex`: `from_server/1` and `from_computer/2` check a message, and give the checked fields or a
  reason from decision 19. Each one has the full list of its messages and fields. Texts and lists have a longest size.
  No function makes an atom from a message.
- Test: `test/koba/computers/message_test.exs`, for AC6 and AC14. A table of wrong messages: unknown, missing, and wrong
  field, too many bytes, and HTML. The reason never repeats the message.

### 3. The files of the connector

- `lib/koba/private_file.ex` gets the rules of `Koba.Api.Key` for a private file. `Koba.Api.Key` then uses it, and the
  tests of K29 do not change.
- `lib/koba/connector/key.ex`: makes a key in `~/.koba/connector-key.new`, and gives it the final name only after the
  server accepted it. `lib/koba/connector/settings.ex` reads `connector.json`, and checks the address of the server.
- Tests: `test/koba/connector/key_test.exs` for AC3, and `test/koba/connector/settings_test.exs` for AC8 and the
  `http://` part of AC17.

### 4. The state of a computer

- `Koba.Workspace.Local` gets `clone/1` and `worktrees/1` with the present reads. `Koba.Work.Rex` gets `here/0`: `works`,
  `off`, or `not_installed`. It does not call `rex hosts`.
- `lib/koba/connector/state.ex`: `all/1` and `folder/2`. It finds the clones, compares real paths, counts the worktrees
  outside, and builds each map from the fields of decision 26 only.
- Tests: `test/koba/connector/state_test.exs`, for AC7 (absolute path, `..`, a link that goes out, no program there),
  AC9 (a remote address with an invented token, a changed file, a commit message), and AC12 (the bytes of the index and
  the refs before and after, and the log of the false `rex`).

### 5. The server side of the connection

- `mix.exs` names `{:websockex, "== 0.5.2"}`. `mix.lock` must not change.
- `lib/koba_web/endpoint.ex`: `socket "/computer", KobaWeb.ComputerSocket`, with `auth_token: true`, no long polling, a
  timeout of 30 s, and 1,000,000 bytes for `max_frame_size` and for `max_fragmented_message_size`.
- `lib/koba_web/computer_access.ex`: a socket runs before all plugs, and Phoenix gives it only some headers. So the
  endpoint overrides `call/2`, and asks this module first: `Access.local?/1`, and no `Origin`. It also catches each
  exception, so that the page of errors for development never shows the key.
- `lib/koba_web/computer_socket.ex` and `computer_channel.ex`. An unknown key or code gives 401. All other refusals and
  errors give another status. The log of the socket, of the join, and of each message is off.
- `lib/koba/computers/connections.ex`: one process that knows the present connection of each computer. A new one replaces
  the older one here, in order, so two connections cannot end each other. It saves the time when a connection ends.
  It starts before the endpoint.
- The channel looks for the computer again at the join and at each message. "Remove" also sends `disconnect` to the
  socket.
- Tests: `test/koba_web/computer_socket_test.exs`, with a real server on a free port and raw requests, for AC11 and AC10.
  `test/koba_web/computer_channel_test.exs` for AC4 (also a removal between connect and join), AC14, and AC18.
  `test/koba/application_test.exs` gets the new process.

### 6. The connector

- `lib/koba/connector/client.ex` is the `websockex` process: join, sign of life, checks of each message, and errors
  without the header. `lib/koba/connector.ex` starts it, does one read at a time, reads every 5 minutes, and connects
  again after 1 s and up to 30 s. Only 401 and `replaced` end it.
- `lib/mix/tasks/koba.connector.ex`: `--add` asks for the code without an echo. It loads the settings with `app.config`,
  and does not start `:koba`.
- **Mix itself listens on a port of 127.0.0.1.** A test project with Elixir 1.19.5 showed it with `lsof`. After
  `Mix.PubSub` and `Mix.Sync.PubSub` ended below `Mix.Supervisor`, no port was open. The task must end both, or AC13
  fails.
- `websockex` gives its state, with the header, to some errors and to telemetry. The client never puts the reason of an
  error in a text, only its kind. No supervisor has the key in its arguments.
- Tests: `test/support/connector_fixture.ex`, with an own home folder, a false `rex`, and a proxy that can stop without
  a close. `test/koba/connector_test.exs` for AC1, AC4, AC5, AC6, AC10, AC17 (a wrong certificate from
  `:public_key.pkix_test_data`), and AC18. `test/mix/tasks/koba_connector_test.exs` starts the real command, for AC10
  (process arguments) and AC13 (`lsof`, no node, no database).

### 7. The pages

- `lib/koba_web/live/computers_live.ex` (`/computers`) and `computer_live.ex` (`/computers/:id`), with the SaladUI card,
  badge, table, dialog, and alert dialog. "Computers" comes after "Map" in the menu, because a test of K6 has the order
  before it.
- Each event asks `@work.allowed?` on the server. The code is only in the assigns of the page that made it.
- Tests: `test/koba_web/live/computers_live_test.exs`, for AC1, AC4, AC5, AC14 (HTML is text), and AC16.

### 8. The texts and the proof

- `README.md`, `AGENTS.md`, `CHANGELOG.md`, `docs/project-board.md`, and the state in the spec.
  `test/koba/connector_docs_test.exs` for AC19, and for AC15: the packages of `mix.lock`, and no file of a connector
  after a normal start.
- `evidence/k34/NOTES.md`: one server and two real connector processes, for AC1, AC4, AC5, and AC13. It also gets the text
  of the ticket for part 2.
- The pages in a real browser at 1280 and 375 pixels, with "connected", "Not connected since", and the code dialog. The
  code in a picture is invented and no longer works.
- `mix precommit`, then the rebase, then `mise run verify`.

## Rules for each invented Koba

- Set `HOME`, `PORT`, `DATABASE`, `KOBA_WORKSPACE`, `KOBA_CONFIG`, and `KOBA_SESSION_PREFIX=test-`, and put the false
  `rex` first in `PATH`. Look at the values before the start.
- **`config/dev.exs` has the fixed name `koba_dev`, and `DATABASE_URL` counts only for `prod`.** A server in `dev` would
  use the real database. The proof uses `MIX_ENV=test` with an own `KOBA_TEST_DATABASE`, and a script outside the
  repository that sets the port and starts the processes. If the script cannot prove the name of the database, it stops.
- Stop only the processes of this proof, by their number.

## Risks

| Risk | What shows it |
|---|---|
| The key in a crash report of `websockex` or Bandit | AC10 makes each process end with an error, and searches the log for the key and its Base64 form |
| `auth_token` needs the normal Base64 alphabet without `=`, and not the one for addresses | AC11 uses a key with `+` and `/` in its Base64 form |
| macOS has `/tmp` as a link, so a path that Git gives looks like one outside | AC7 has a folder below a link |
| The database does not answer during a connect, and the connector ends | AC5: only 401 ends it |
| `git status` starts a file watcher that the clone names | AC12: the new reads use `core.fsmonitor=false` |
