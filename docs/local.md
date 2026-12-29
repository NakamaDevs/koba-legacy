# Update Koba in seconds

This guide is for the Koba that you use each day on your own computer. It is a built release in its own folder, so a
change in the repository does not change it. The rules are in [K51](specs/k51-fast-restart.md). To change the code of
Koba, use `mise run server` with another database and another port.

## Install

You need the same programs as for `mise run server`, and the PostgreSQL of `compose.yaml`. The release uses the
database `koba_dev`, so the tickets, the runs, and the history stay.

1. Build the newest release. The present Koba goes on during this time:

   ```sh
   mise run local:update
   ```

2. Read `~/.koba/local/settings`. The command made this file from the settings of your terminal.
3. Stop the present Koba with Ctrl-C.
4. Start the release in a terminal that stays open:

   ```sh
   mise run local:start
   ```

The address stays <http://127.0.0.1:4150>, and the end of each page shows the version. If a migration is new, the
command first makes a backup and shows its path.

## Update

Use another terminal than the one of Koba:

```sh
mise run local:check             # report restart risks without a build
mise run local:update -- --safe  # stop before the build or the switch if work is at risk
mise run local:update            # the newest release
mise run local:update v0.29.0    # one version
```

The check reads the running release. It does not build, migrate or restart Koba.
Older releases can report an unknown number of Rex runs.
With `--safe`, the updater checks risk before the build and again before the switch.
It refuses a missing response or known interruptions. Do not combine it with `--yes`.
The two checks are snapshots. Work can start after the second one.

An ordinary update builds while Koba works. It asks before a known interruption.
With `--yes` you accept that interruption in advance.
Rex owns its processes across a restart of Koba. Check the session and the latest result after the switch.
An ordinary headless step can start again. A durable step can reconnect to its detached program.
The command shows how long Koba gave no answer.

If the build fails, nothing changed. If the new version does not work and it has no migration, the version before
starts again by itself. If a migration ran, Koba stays stopped, and you decide.

To start the same version again, for example after a change of the settings, use `mise run local:restart`.

## A release of the queue

A release task of the queue ([K86](specs/k86-release-in-the-queue.md)) uses these commands. They ask nothing, and a
person does not need them.

| Command | What it does |
|---|---|
| `perl scripts/local.pl build COMMIT` | Builds a commit of this checkout. It can be missing on the server. The present Koba goes on |
| `perl scripts/local.pl switch COMMIT` | Changes to this build, and never builds. Status 10 says that Koba cannot change now, for example because a restart ends work. Status 11 says that the build is missing. Both change nothing |
| `perl scripts/local.pl running` | Prints only the number of the version that answers |

`switch` also gives 10 when the new version changes the database while a durable headless step is open. The way back
refuses in this case, so Koba waits first.

## Go back

```sh
mise run local:back
```

Koba goes to the version before the last update. If the last update had a migration, the data also goes back to the
time of the update. The command says this first, and asks you.

Nothing goes away. The present data gets a backup, and its database stays with the name `koba_dev_before_` and the
time. A run that started after the update is not in the older data, so look at its branch and its session in Rex.

## Settings

`~/.koba/local/settings` has one `NAME=value` in each line, without quotes. Only you can read it. A value there wins
over the terminal. Koba reads the file at each start, but it reads the token of 1Password only with `mise run
local:start`.

| Setting | What it has |
|---|---|
| `SECRET_KEY_BASE` | The random key of the cookies. The first command makes it |
| `KOBA_WORKSPACE` | The folder that holds your repositories |
| `PORT` | The port. Without it, 4150 |
| `KOBA_DATABASE_URL` | Another database, as `ecto://USER:PASSWORD@localhost:54391/NAME`. It must be in the PostgreSQL of `compose.yaml`, because the backup uses it |
| `OSHABERI_API_TOKEN` | A reference to 1Password, `op://...` |

The other settings are the ones of the [README](../README.md#run). The file does not get your keys, such as
`LINEAR_API_KEY`. Koba takes them from the terminal of `mise run local:start`.

## The development preview with Tidewave

The preview is a second Koba for the work on the pages. It is not your Koba. It has its own database
(`koba_test_gh119_tidewave` in the PostgreSQL for tests, port 54392), an empty workspace in a temporary folder, and
only example data of the owner `example`. It reads no tracker, it has no key, it sends no notification, and it
cannot start Rex. So an agent can read it and point at its pages without a risk for real work.

Start it in a terminal of the repository:

```sh
mise run preview:tidewave
```

Then open `http://localhost:4198`. The terminal stays in use. To stop the preview, press Ctrl+C two times in that
terminal. The database of the preview stays, and the next start uses it again. To stop the PostgreSQL for tests
too, use `docker compose stop postgres-test`.

Tidewave gives three things, all on the same address:

- The toolbar in the browser. Select an element of a page, and Tidewave gives its file and its line.
- The IDE page `http://localhost:4198/tidewave`.
- The MCP server `http://localhost:4198/tidewave/mcp` for a coding agent.

The limits:

- Tidewave is only in the build `dev`, and only with `KOBA_TIDEWAVE=1`. The task sets it. The builds `test`
  and `prod`, and thus your Koba of `mise run local:start`, do not have the package.
- Only a direct request from this computer gets the tools: the address `127.0.0.1` or `localhost`, and no header
  of a proxy (`Forwarded`, `X-Forwarded-*`, `X-Real-IP`, `Tailscale-*`, `Via`). Koba in the server mode never
  gives them. Do not put a tunnel or a proxy before port 4198.
- The tools of Tidewave can run code and SQL in the preview. They work on the example data only. Do not point the
  preview at a real workspace or a real database, and do not give it a key.
- The preview is read-only for work: it starts no agent and no program of a step.

The entry for an agent is in the MCP configuration of your workspace or of your user, not in this repository.
Add only this entry, and keep the other entries of the file as they are:

```json
{ "mcpServers": { "koba-preview": { "type": "http", "url": "http://localhost:4198/tidewave/mcp" } } }
```

The entry has no token and no path of your computer. It works only while the preview runs.

The safe check, after a start, uses only tools that read:

```sh
curl -s -X POST http://localhost:4198/tidewave/mcp \
  -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"check","version":"1"}}}'
```

The answer names the server `tidewave`. Then ask the agent for `tools/list`, and for the tool
`get_source_location` with `KobaWeb.HomeLive`. Do not use `project_eval` or `execute_sql_query` for the check.
The same request with the header `Via: 1.1 test` must not reach Tidewave: it gets a page of Koba, and not an
answer of MCP.

## The local pilot with a simulated outside world

`mise run pilot:local` starts a separate Koba on `http://127.0.0.1:4199`. It needs Docker, `jq`, and `curl`. It
uses no real GitHub, Linear, Discord, OSV, Claude Code, Codex, or Rex, and no repository of the owner.

- The switch is `KOBA_SIMULATE=1`. `Koba.Outside` then gives each address of the simulator, and Koba refuses a
  request to a real address. Koba starts `claude`, `codex`, `rex`, and `gh` only from `priv/simulator/bin`.
- Each page shows "Simulated outside world". The page `/simulator` shows each write of Koba, each request
  that the simulator did not know, and the state. Its button gives the seed again.
- The seed is `priv/simulator/seed.json`. The repositories are `pilot-org/orbit`, `pilot-org/atlas`, and
  `pilot-org/relay`. The simulated agent does one scenario for each ticket of `pilot-org/orbit`: #1 has no
  problem, #2 fails a check one time, #3 asks a question, and #4 gets the limit of the account one time.
- The files are in `/tmp/koba-pilot`: a home folder, a Git server for each repository in `remotes`, the clones in
  `workspace`, and `koba.json`. A push, a tag, and a merge are real there. The database is `koba_pilot` on the
  PostgreSQL of the tests, port `54392`.
- An agent works headless. The simulated `rex` opens no terminal.
- The notifications of this computer are off. Koba sends a question or a failure to the simulated Discord
  after you turn a repository on in the page Notifications.
- The key of the API is in `/tmp/koba-pilot/home/.koba/api-key`. To start ticket #1:

  ```sh
  curl -X POST -H "authorization: Bearer $(cat /tmp/koba-pilot/home/.koba/api-key)" \
    -H 'content-type: application/json' -d '{"place":"headless"}' \
    http://127.0.0.1:4199/api/tickets/pilot-org/orbit/1/start
  ```

- Stop the pilot with Ctrl+C, two times. `mise run pilot:reset` removes its folder and its database.
- `KOBA_PILOT_ROOT` and `KOBA_PILOT_PORT` change the folder and the port.

## When something does not work

- `mise run local:status` shows the version that works, the ones before, and their backups.
- The log is in the terminal of `mise run local:start`.
- "Another Koba uses this database": stop the other Koba first. A development copy with the same database also counts.
- After an error, Koba starts again by itself, at most 5 times. Then use `mise run local:start`.
- The backups are in `~/.koba/local/backups`. No command removes them, so remove old ones by hand. Also remove an old
  database `koba_dev_before_...` by hand when you do not need it.
