# K37, part 1: plan

Spec: [K37](../../docs/specs/k37-run-on-a-server.md). Each change starts with its tests, which must fail first. The name
of a test has its identifier, for example `K37-AC9`. All names, keys, and data are invented.

## Before the build

- Changes 1 to 4 can start before #74 is on `main`, except the part of change 3 that needs its server mode.
- **Rebase on `main` after the release of #74, before change 5.** Keep both rows in `README.md` and in
  `docs/specs/README.md`. Read `Koba.ServerMode`, `Koba.Application`, `KobaWeb.Guard`, and the spec of K36 again.
- Run `mise run checks:setup`, because the worktree has no dependencies.

## What the checks of this step showed (2026-12-28)

| Fact | Result for the plan |
|---|---|
| No image `hexpm/elixir` has Elixir 1.19.5 with Erlang 28.5.0.10 or later | Start from `hexpm/erlang`, and get the official `elixir-otp-28.zip` with its SHA-256 |
| Erlang 28.5.0.10 is from 2026-12-09 and corrects the advisories of that day. 28.5.0.11 is from 2026-12-21 | Use 28.5.0.10. Look for new advisories again before the release |
| Alpine 3.25.1 has old BusyBox packages with 4 open advisories. The corrected ones are from 2026-12-17 | Install the packages with their exact versions |
| The official image `18.7-alpine3.25` has the same packages, an old `krb5-libs`, and a `gosu` with critical advisories | An own image for `db`. A trial of both bases with the corrections had 0 findings in `trivy` |
| PostgreSQL works as `postgres`, with a read-only file system, no capability, and `/tmp` and `/var/run/postgresql` in memory | Use this in the Compose file |
| `postgres` can write to a new volume at `/var/lib/postgresql`, because the volume gets the owner of this folder | The one-time services mount the volume of the backups there |
| `wget` of BusyBox gives the status 1 without a server | Use it for `HEALTHCHECK` |
| Compose accepts an image as `sha256:<id>` | The proof needs no registry |
| `mdex_native` has files for musl on both platforms | Not run yet. Change 1 shows it first |

The first images, each one for both platforms:

| Image | Digest | Date |
|---|---|---|
| `hexpm/erlang:28.5.0.10-alpine-3.25.1` | `sha256:908cb7aa1f1e326f6b05f289aca3cdca53c4669a0a5dd6a21efb8124f5e66f23` | 2026-12-16 |
| `alpine:3.25.1` | `sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e` | 2026-12-16 |
| `postgres:18.7-alpine3.25` | `sha256:8b91ad9fee480dd9c050dd82285299bd6922db2a7cf19afb00fdb936ec561ce5` | 2026-12-17 |
| `caddy:2.11.9-alpine`, only for the proof | `sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0` | 2026-11-13 |

`elixir-otp-28.zip` of 1.19.5 has the SHA-256 `ca481510feb6dabc875bba43e44b25c7abafa53bd7a103639851b7aeace8a022`.
The packages: `busybox`, `busybox-binsh`, and `ssl_client` 1.38.0-r13, `krb5-libs` 1.22.5-r0, `libstdc++` 15.2.0-r9,
`libncursesw` 6.6_p20261114-r0, and `git` 2.56.1-r0 only for the build. Their dates are from the list for `aarch64`.

`caddy` has open advisories. It is only a tool of the proof, and no deploy uses it.

## The changes, in order

### 1. The images

- `.dockerignore` starts with `*`, and then names only `mix.exs`, `mix.lock`, `config`, `lib`, `priv`, and `assets`. It
  leaves out `priv/static/assets` and the files that `phx.digest` makes.
- `Dockerfile` has three targets:
  - `build`: Erlang, Elixir, `git`, the dependencies of `prod`, `mix assets.setup`, `mix compile`, `mix assets.deploy`,
    and `mix release`. Compile before the assets, because `app.js` needs `phoenix-colocated`. `priv/work` must be there
    before the compile, because `Koba.Work` reads it then.
  - `db`: PostgreSQL with the corrected packages and without `gosu`.
  - `app`, the last one: Alpine, the packages, the release, a user with a fixed number, `HEALTHCHECK`, and `CMD`.
- The settings in `app`: `PHX_SERVER=true`, `PORT=4000`, `HOME=/tmp`, `RELEASE_TMP=/tmp`,
  `RELEASE_DISTRIBUTION=none`, and `ERL_CRASH_DUMP_BYTES=0`.
- **Build for `linux/arm64` first, and run one call of `MDEx` in the image.** This shows musl early. If it fails, use
  Debian for `build` and `app`, and take Perl out.
- Test: `test/koba/server_files_test.exs` for the texts of AC1 and AC2. It reads the two files and builds nothing.

### 2. `Koba.Release.migrate`

- `lib/koba/release.ex`: `migrate/0` loads the program with `Application.load/1`, and uses `Ecto.Migrator.with_repo/2`.
  It never starts `:koba`, so the check of `KOBA_SERVER` in `Koba.Application` does not run.
- First it compares the versions in the database with the files of the image. For an unknown one, it raises a text with
  the version and "restore the backup of this version". It runs no migration then.
- An error must not show `DATABASE_URL`.
- Test: `test/koba/release_test.exs` for AC9 and AC10, with an own new database that the test removes. It compares the
  tables and `schema_migrations` before and after. It also proves that no process of Koba started.

### 3. The projects from the environment

- `lib/koba/config.ex`: `parse/2` gets a text and the name of its source. `load/1` uses it. The errors name
  `KOBA_CONFIG_JSON` when the text comes from there.
- `config/runtime.exs` puts `KOBA_CONFIG_JSON` in `:config_text`. An empty text counts as missing.
- `lib/koba/workspace.ex`: `read_config` takes this text first. `owners/1` does not use `config.exs` in the server mode.
  This last part needs #74, so do it after the rebase.
- `lib/koba/workspace/poller.ex` does not look at a file when the text comes from the environment.
- `lib/mix/tasks/koba.setup.ex` writes a file, so it stops with a text when `KOBA_CONFIG_JSON` is set.
- `config_notice` in `core_components.ex` and `repositories_live.ex` say which setting is missing. Use the present
  alert of SaladUI.
- Tests for AC17: `test/koba/config_test.exs`, `test/koba/workspace_test.exs`, and
  `test/koba_web/live/repositories_live_test.exs`. The present tests of K7 must not change.

### 4. The Compose file

- `deploy/compose.yaml` with `app`, `db`, `backup`, `migrate`, and `restore` (profile `restore`). Each necessary setting
  uses `${NAME:?NAME is missing}`.
- `user`, `read_only`, `tmpfs`, `cap_drop: [ALL]`, `no-new-privileges`, `init`, and the limits are in each service.
- The commands of `backup` and `restore` are in the file, because no folder of the server is permitted. Write `$$` for a
  `$` of the shell.
- `backup`: `umask 077`, `pg_dump -Fc` to a name with `.part`, `pg_restore -l`, `mv`, and then remove all but the newest
  10. **It never removes the backup that a restore needs.** The backup before the way back can otherwise remove the
  oldest one, and this can be the one that the owner selected.
- `restore`: without a name, it shows the list. It accepts only the form of the names that `backup` makes. It restores
  into `koba_restore` with `--exit-on-error`, and then changes both names in one transaction. At its start, it repairs
  what a stopped restore left.
- Test: `server_files_test.exs` for AC6 and AC7, with the JSON of `docker compose config`. It starts no container. For
  AC7, it removes and empties each setting one by one, and looks for the values of the other ones in the text.

### 5. The way back

- `deploy/back.sh <image> <backup>`, for `sh`, without tools that a server can miss. It accepts `name@sha256:<64>` and
  `sha256:<64>`.
- The order: the arguments, the settings, the image, and the backup. Only then stop `app`, make a backup, restore, and
  start `app` with `--no-deps --wait`. Without `--no-deps`, Compose makes a second backup.
- If the restore fails, start the old `app` again, because its data did not change. Then exit with a status that is not
  0.
- Test: `server_files_test.exs` for the wrong arguments of AC13, with a false `docker` that writes its calls to a file.

### 6. The proof with containers

`mise run verify:server` starts `scripts/server/proof.sh`. An argument runs only one part.

| Part | Criteria | How |
|---|---|---|
| `images` | AC1, AC2, AC3 | Build both platforms. Run `migrate` on both. List all files and programs. Scan with `trivy` |
| `safe` | AC4, AC5, AC6, AC7, AC8 | Look at the container from inside. Stop the program with `SIGSTOP` for "unhealthy". Add an invented `db` to the network of the proxy |
| `data` | AC9 to AC13 | Version 2 is `FROM` version 1 with one migration more. Compare a checksum of each table |
| `proxy` | AC14, AC15, AC16 | Caddy with an own authority, the provider, a client, and a connector |

- `images` comes first. Then the other three parts run at the same time, each one with its own Compose project. So the 5
  minutes of AC15 do not add to the time of the other parts.
- Each Compose project has the name `koba-k37-<number>-<part>`. A `trap` removes only things with this name, also after
  `INT` and `TERM`.
- **Do not remove the image of PostgreSQL or Caddy that was there before.** On this computer, `postgres:18-alpine` is
  the same image as the base of `db`.
- AC19: write the lists of all containers, networks, volumes, and images before and after. All names from before must
  still be there, and no name of the proof. Other work on this computer can add names.

The part `proxy`:

- The provider, the client, and the connector run in the target `build`, which has Elixir and `git`. So nothing uses
  `~/.koba` or the real Rex, and no new image is necessary.
- K36 accepts `http://` only on the same computer. So the provider runs in the network of the container of `app`, and
  its issuer is `http://127.0.0.1:9100`. Its `authorization_endpoint` is an `https://` address of the proxy, for the
  browser. After a new start of `app`, start the provider again.
- Look at the open ports for AC4 in the part `safe`, because it has no provider.
- Caddy has the name `koba.example.test` on the network of the proxy, with port 443. So the `Origin` is the one that K36
  needs. For the real browser, Caddy also has a free port on 127.0.0.1, and Chromium maps the address with
  `--host-resolver-rules`.
- The connector gets the authority with the option `:cacerts` of `Koba.Connector`. It has an own `HOME`, one invented
  clone, and a false `rex`.
- The client signs in, opens the live connection of the page Computers, and waits for the change that the connector
  makes. Without a session, it asks for a page, `/api/status`, and the live connection.
- AC15 compares the connection at the start and after 5 minutes. It must be the same one.

### 7. The guide

- `docs/server.md` in the order of decision 29. All names are below `example.com`. `README.md` links to it, and its part
  "On a server" keeps only what the guide does not have. The tests of K36 read `README.md`, so do not
  remove their texts.
- Test: `test/koba/server_guide_test.exs` for AC18 and AC19. It compares the settings of the Compose file with the
  guide, and the commands of the guide with the proof. Each host name in the files of this ticket must be an invented
  one, or one of a public source that a list in the test names.

### 8. The evidence and the documents

- AC3, all tests with Erlang 28.5.0.10 and Elixir 1.19.5: on this computer with `mise exec erlang@28.5.0.10`, an own
  `MIX_BUILD_PATH`, and the parts of `scripts/test_run.pl`. A build of this Erlang for macOS exists. Do not change
  `mise.toml` for it. The evidence says that these tests ran on macOS and not in the image.
- `evidence/k37/NOTES.md`: the results, the dates, the advisories, the size, and the memory from `docker stats`.
- In a real browser at 1280 and 375 pixels: the sign-in, Computers, and Repositories without `github_owners`.
- `CHANGELOG.md`, `AGENTS.md` (an agent does not deploy to a real server or run `deploy/back.sh` there),
  `docs/project-board.md`, and `scripts/test_times.txt`.
- `mix precommit`, then `mise run verify`, then `mise run verify:server`.

### 9. The advisories and the workflow (added on 2026-12-28)

- `evidence/k37/NOTES.md` says for each of the 8 advisories which function has the defect, and if Koba can reach it.
  `scripts/server/versions.sh` permits exactly these 8. Test: `server_files_test.exs` for AC3.
- `.github/workflows/image.yml` has three jobs: `check`, `build`, and `publish`. Its commands are in
  `scripts/server/image.sh`, so a test can run them with false programs. It uses the settings of `scripts/server/lib.sh`.
- Test: `test/koba/image_workflow_test.exs` for AC20 to AC22. Also `actionlint`, and one real build and start here.
- The first real run is after the release. The notes say that it is not proven yet.

### 10. The corrections of the review (added on 2026-12-28)

- `deploy/back.sh`: a lost connection before the restore starts the old `app` again, also with `dash`. From the restore on,
  `restore` and `migrate` are containers without the terminal, and the number of the database decides which app starts.
  Tests: `server_files_test.exs` and the part `data` send `HUP` and `INT` to all programs of the script, before the
  restore, during it, and during the migration, for AC13.
- `docs/server.md` and the limits of the spec: a value of `.env` between two `'`, and the second name `app`.
- `docs/server.md`, Dokploy: copy `back.sh` into the folder of the service, and again after each deploy. Test:
  `server_guide_test.exs` for AC18.
- `scripts/server/data.sh`: the check of the order of AC11 needs a start of `backup` in the events.
- `scripts/server/data.sh`: `app` must be healthy before the checks of AC13. Before, the part for AC12 left a deleted row,
  so `app` did not run, and "app did not stop" proved nothing.
- `scripts/server/proof.sh`: the end also removes a container that Compose was replacing. Its name starts with a number.
- `test/support/agent_fixture.ex` is the one of `main`. Version 0.27.1 has the longer limit there, so this ticket does not
  change it.
- `mint` has a new advisory from 2026-12-28. The owner answered on the same day: "Release before the
  update". So `versions.sh` permits it, only for 1.12.1. #80 makes the update from 2027-01-04. The spec, the notes, and the test
  say that only a server that Koba asks can use the defect.
- Commit `2dc507b`: three tests depended on the speed of the computer, and this stopped the push. `test/koba/connector_test.exs`
  waits up to 30 seconds for the state of the connector. `test/koba/release_test.exs` gives a new Erlang 120 seconds. In
  `test/koba/command_test.exs`, one look takes 5 seconds, and the text of K32-AC1 in `docs/specs/k32-faster-tests.md` says the
  same. `evidence/k32/NOTES.md` names the new limit. No code of Koba changed.
- `evidence/k37/NOTES.md`: the advisory of `mint` also covers HTTP/2. The notes name this function, and why Koba does not use it.
- The workflow was not in 0.28.0, because the owner first did not permit it. On the same day, the owner approved it for its own
  change after the release. So the workflow, its script, its test, and K37-AC20 to K37-AC22 are back.

## All files of the ticket

| Part | Files |
|---|---|
| The images | `Dockerfile`, `.dockerignore` |
| The deploy | `deploy/compose.yaml`, `deploy/back.sh` |
| The workflow | `.github/workflows/image.yml`, `scripts/server/image.sh` |
| The code | `lib/koba/release.ex`, `lib/koba/config.ex`, `lib/koba/workspace.ex`, `lib/koba/workspace/poller.ex`, `lib/koba/tickets/store.ex`, `lib/mix/tasks/koba.setup.ex`, `lib/koba_web/components/core_components.ex`, `lib/koba_web/live/repositories_live.ex`, `config/runtime.exs` |
| The proof | `mise.toml`, `scripts/server/proof.sh`, `scripts/server/lib.sh`, `scripts/server/images.sh`, `scripts/server/versions.sh`, `scripts/server/safe.sh`, `scripts/server/data.sh`, `scripts/server/proxy.sh`, `scripts/server/provider.exs`, `scripts/server/client.exs`, `scripts/server/connector.exs`, `scripts/server/Caddyfile` |
| The tests | `test/koba/server_files_test.exs`, `test/koba/server_guide_test.exs`, `test/koba/image_workflow_test.exs`, `test/koba/release_test.exs`, `test/koba/config_test.exs`, `test/koba/workspace_test.exs`, `test/koba/git_fixture_test.exs`, `test/koba/observer_test.exs`, `test/koba/command_test.exs`, `test/koba/connector_test.exs`, `test/mix/tasks/koba_setup_test.exs`, `test/koba_web/live/repositories_live_test.exs`, `scripts/test_times.txt` |
| The documents | `docs/server.md`, `docs/specs/k37-run-on-a-server.md`, `docs/specs/k32-faster-tests.md`, `docs/specs/README.md`, `README.md`, `AGENTS.md`, `CHANGELOG.md` |
| The evidence | `evidence/k37/PLAN.md`, `evidence/k37/NOTES.md`, `evidence/k32/NOTES.md`, `evidence/k37/sign-in-1280.png`, `evidence/k37/sign-in-375.png`, `evidence/k37/computers-1280.png`, `evidence/k37/computers-375.png`, `evidence/k37/repositories-1280.png`, `evidence/k37/repositories-375.png` |
| Only for the release | `mix.exs` |

The evidence of each criterion is in the last table of [the notes](NOTES.md).

## Risks

| Risk | What shows it |
|---|---|
| Alpine removes an old package version, and the build stops | The build fails with the name. Take a corrected version that is 7 days old. An image that exists does not change |
| An advisory comes between the build and the release | Scan again in the proof and before the release |
| The emulator of `amd64` is slow or stops the compiler | Only AC1 uses it. Build it one time, and not at the same time as the other parts |
| `up --wait` sees a service that ended as a failure | The part `data` starts with the commands of the guide |
| 1 GB is not sufficient for `app` | `docker stats` in the part `proxy`. A changed value goes into the spec |
| A backup has a good list but damaged data | The restore into a new database finds it. AC12 changes bytes in the middle of a backup |
| A wrong `Host` or `Origin` gives 403 | The client and the browser use the address without a port |

## For the coordinator, after the release

With the yes of the owner, start the workflow: `gh workflow run image.yml -f tag=v0.28.0`. Its summary has the values of
`KOBA_IMAGE` and `KOBA_DB_IMAGE` with their digests. Then do the checks of the notes, and correct what the first run shows.
