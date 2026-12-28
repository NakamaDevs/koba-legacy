# K37: Run Koba on a server with Docker Compose

Issue: [#58](https://github.com/NakamaDevs/koba/issues/58), part 1. Release: `v0.28.0`. State: in work.

## Goal

The owner can run Koba on a server that has Docker Compose and a reverse proxy with HTTPS. The pages are available
when the computers sleep. Each deploy makes a backup first, and one command goes back to the version before with its
data.

This spec uses the server mode of K36 ([#74](https://github.com/NakamaDevs/koba/issues/74)), and does not change its
rules. The server reads GitHub and Linear, and shows the tickets and the computers. It starts no agent and publishes
nothing. The settings page, the move of the history, and the schedule are part 2 of the ticket.

## Decisions

**The image**

1. **A `Dockerfile` builds a `mix release`** for `linux/arm64` and `linux/amd64`. Each image that it starts from has a
   version and a digest. The digest is the one for both platforms.
2. **The final image has only the release and what the release needs.** It has no `git`, `gh`, `rex`, `claude`, `perl`,
   `curl`, compiler, `mix`, or source of Koba. `.dockerignore` names what goes into the build, and not what stays out.
   So a new private file cannot get into the image.
3. **Erlang in the image is 28.5.0.10 or later,** because 28.4.1 of `mise.toml` has open critical advisories. All tests
   run one time with the Erlang and the Elixir of the image.
4. **Each image and each new package is at least 7 days old and has no open advisory.** If an advisory has no
   correction yet, take the package out or take another base. If that is not possible, the owner decides before the
   release. On 2026-12-28, the official image of PostgreSQL 18.7 has an old `gosu` with open critical advisories, and
   old packages. So the same `Dockerfile` also builds the image of `db`: the official image with the corrected
   packages and without `gosu`. `db` starts as the user `postgres`, so it does not need `gosu`.
5. **The program is not root, and it can write only to `/tmp`,** which is in memory. It has no Linux capability and
   cannot get more rights. It opens only the port of the pages. The distribution of Erlang is off, so the cookie in a
   release gives no access. Koba writes no crash dump, because a dump has the secrets.
6. **`HEALTHCHECK` asks `GET /health`** from inside, with a program that the image already has.

**The migration**

7. **`Koba.Release.migrate` runs the new migrations and starts no part of Koba.** It needs only `DATABASE_URL` and
   `SECRET_KEY_BASE`. An error gives an exit status that is not 0.
8. **It refuses a database that is newer than the image.** If the database has a migration that the image does not
   know, the command changes nothing. Its text says to restore the backup of this version first.

**The Compose file**

9. **`deploy/compose.yaml` has two services that stay, `app` and `db`.** Each deploy also runs two services one time
   and in this order: `backup`, then `migrate`. The new `app` starts only after both were good. The service `restore`
   runs only by hand.
10. **Compose stops the old `app` before the backup, so nobody writes after it.** If the backup or the migration fails,
    no `app` runs, and the owner corrects the cause or goes back. A short stop at each deploy is good for one owner.
11. **`KOBA_IMAGE` names the image of Koba, and `KOBA_DB_IMAGE` the one of `db`, each with a digest.** The file has no
    default for them, and it builds nothing. A new version of Koba changes only `KOBA_IMAGE`.
12. **All settings come from the environment.** If a necessary one is missing or empty, Compose names it and starts and
    stops nothing:

    | Setting | What it has |
    |---|---|
    | `KOBA_IMAGE` | The image, as `name@sha256:...` |
    | `KOBA_DB_IMAGE` | The image of the database, as `name@sha256:...` |
    | `KOBA_PROXY_NETWORK` | The Docker network of the reverse proxy. It must exist |
    | `KOBA_DB_PASSWORD` | Letters and digits. Compose makes `DATABASE_URL` from it |
    | `KOBA_CONFIG_JSON` | The projects (decision 17) |
    | `GITHUB_TOKEN` | A token that can only read |
    | `SECRET_KEY_BASE`, `PHX_HOST`, and the four `KOBA_OPENID_*` | As in K36 |
    | `LINEAR_API_KEY` | Optional |

    The file sets `KOBA_SERVER=true` itself. Each service gets only the settings that it needs.
13. **The file opens no port of the server.** The proxy reaches `app` on the network of `KOBA_PROXY_NETWORK`, with the
    name `koba` and port 4000. The file has no labels of a proxy. The guide shows them.
14. **`db` is only on an own network without a way out.** `app` finds it with the name `koba-db`, because another
    project on the network of the proxy can also have a service `db`.
15. **No service gets the Docker socket, a folder of the server, or more rights.** Data is only in two volumes: the
    database and the backups. `app` gets neither of them.
16. **Each service has a limit of memory, CPU, processes, and log size.** `app` has 1 GB and 1 CPU, and `db` has 512 MB
    and 1 CPU. The proof measures both, and a changed value goes into this spec. `app` and `db` start again after a
    failure and after a new start of the server.

**The projects**

17. **`KOBA_CONFIG_JSON` has the text of `koba.json`** ([K7](k7-workspace-file.md)). It wins over `KOBA_CONFIG` and the
    file of the workspace, on each computer. Compose cannot give a text to a read-only container as a file, and a
    folder of the server is not permitted.
18. **In the server mode, no project comes from the image.** The GitHub accounts of `config.exs` do not count there.
    Without `github_owners`, Koba reads no account, and the page Repositories says which setting is missing. A text
    that is not correct shows the error of K7, and the last good projects stay.

**The backup and the way back**

19. **PostgreSQL 18 makes the backup with its own `pg_dump`,** in the image of `db`. The name of a backup has its UTC
    time and the start of its SHA-256, so a restore finds each damage. The backup is there only after `pg_restore` could read its list. A part of a backup never has the name of a
    good one. Koba keeps the newest 10. Only the user of the database can read them.
20. **`sh deploy/back.sh <image> <backup>` goes back.** Without arguments, it shows the backups. It checks both
    arguments, stops `app`, makes a backup of the present state, restores, runs the migrations of the image, starts it, and
    waits until it is healthy. The migrations are for a backup that is older than the image. Until the restore is
    complete, a failure starts the old `app` again.
21. **A restore goes into a new database first.** Only a complete one takes the place of the present one. A damaged
    backup changes nothing.
22. **The way back uses no `down` migration,** because some migrations of Koba cannot give deleted data back.

**The guide**

23. **`docs/server.md` has each step for a person,** with invented names: the settings and how to make each secret, the
    token that can only read, the client of the OpenID provider, the proxy, the first deploy, a new version, the backup,
    the way back, and how to add a computer. It has a part for Dokploy. There, the owner also changes `KOBA_IMAGE` in
    the settings, or the next deploy brings the newer version again.

## Limits

- What Koba stored after a backup is not in it. After the way back, the owner can need to add a computer or sign in
  again. The backup of decision 20 still has this data.
- The backups are on the disk of the server. A lost disk loses them too. The guide shows how to copy one.
- `/health` says that the pages answer. It does not check the database.
- An administrator of Docker on the server can read the settings.
- A new `KOBA_DB_PASSWORD` does not change the password of a database that exists. The guide has the command.
- Koba cannot see which rights `GITHUB_TOKEN` has. The guide makes one that can only read.
- A provider or a proxy with a private certificate authority is not supported.
- A new main version of PostgreSQL needs a new spec.
- The first deploy, its DNS record, and the first sign-in with the real provider are after the release, with the yes of
  the owner. The release itself puts no image in a registry.
- `mise.toml` keeps its Erlang version. A new ticket changes it.

## Criteria

All names, accounts, keys, and projects are invented. "The proof" is `mise run verify:server`. It builds the images and
uses real containers with an own project name, ports, networks, and volumes, a real reverse proxy with HTTPS, and an
invented OpenID provider. No test uses port 4150, `koba_dev`, `~/.koba`, the container `koba-postgres-1`, or a real Rex
session.

```gherkin
Scenario: K37-AC1 The image is the same each time and for both platforms
  When a test reads the Dockerfile and the Compose file
  Then each image that they name has a version and a digest, except KOBA_IMAGE and KOBA_DB_IMAGE
  And the build for linux/arm64 and for linux/amd64 is good, and both run Koba.Release.migrate

Scenario: K37-AC2 Only the necessary things are in the image
  Given a worktree with an invented koba.json, .env, and mise.local.toml
  When the image is built
  Then it has none of these files, no value of a setting, and no program that decision 2 excludes

Scenario: K37-AC3 The versions
  Then the evidence has the date and the advisories of each image and each new package
  And each one is at least 7 days old and has no open advisory
  And all tests pass with the Erlang and the Elixir of the image

Scenario: K37-AC4 The rights of the program
  When app runs
  Then its user is not root, it has no capability, it cannot write outside of /tmp, and it opens only port 4000
  And the settings are not in its log

Scenario: K37-AC5 The health
  When Koba answers /health
  Then Docker says that app is healthy
  And when Koba does not answer, Docker says that app is unhealthy

Scenario: K37-AC6 The Compose file keeps the server safe
  When a test reads the result of docker compose config
  Then no service has a port of the server, the Docker socket, a folder of the server, or more rights
  And each service has the limits of decision 16, and each one gets only the settings that it needs

Scenario: K37-AC7 A missing setting
  Given a Koba that runs
  When one necessary setting of decision 12 is missing or empty
  Then the command names this setting and shows no value of another one
  And no container starts, stops, or changes

Scenario: K37-AC8 The database is alone
  Given another service with the name db on the network of the proxy
  When Koba starts
  Then app uses its own database, and a container on the network of the proxy cannot reach it

Scenario: K37-AC9 The migration
  Given an empty database
  When Koba.Release.migrate runs two times
  Then the first one makes all tables, the second one changes nothing, and no page, poller, or agent starts
  And a migration with an error gives an exit status that is not 0, and the new app does not start

Scenario: K37-AC10 A newer database
  Given a database with a migration that the image does not know
  When Koba.Release.migrate runs
  Then it changes nothing, gives an exit status that is not 0, and says to restore the backup of this version

Scenario: K37-AC11 A backup before each migration
  Given a Koba with data
  When the owner deploys an image with a new migration
  Then a backup from before the migration is there, and only its user can read it
  And when the backup fails, no migration runs, the new app does not start, and no file has the name of a good backup
  And after 11 deploys, the newest 10 backups are there

Scenario: K37-AC12 Restore a backup
  Given a backup, and data that changed after it
  When the owner restores it
  Then each table has the same rows as at the time of the backup, and a table that came later is gone
  And a damaged or an unknown backup changes nothing, and the text says why

Scenario: K37-AC13 Go back
  Given version 1 with data, and then version 2 with a new migration
  When the owner runs deploy/back.sh with the image and the backup of version 1
  Then version 1 is healthy with its data, and a backup of the state of version 2 is there
  And an image without a digest, or a missing argument, stops nothing and changes nothing

Scenario: K37-AC14 Use it through the proxy
  Given the proxy with HTTPS and the invented provider
  When the owner opens the address and signs in
  Then a live page connects and shows a change without a new load
  And without a session, a request gets no data

Scenario: K37-AC15 A connector through the proxy
  Given a real connector process with an invented workspace
  When it connects through HTTPS with a code
  Then the page Computers shows its state, and the same connection is open after 5 minutes
  And after a restart of app, the connector connects again by itself

Scenario: K37-AC16 A restart
  When app and db stop and start again, in each order
  Then Koba becomes healthy without help, and the session, the computers, and the tickets are still there

Scenario: K37-AC17 The projects come from the server
  Given KOBA_CONFIG_JSON with invented projects
  When Koba runs in the server mode
  Then it reads only the accounts of this text, and none of config.exs
  And without github_owners, or with a wrong text, the page says what to correct, and Koba reads no other account
  And without the server mode and without KOBA_CONFIG_JSON, the projects are the same as before

Scenario: K37-AC18 The guide
  When a test reads docs/server.md
  Then it has each setting of the Compose file and each command of decision 20, and README.md links to it
  And the proof uses the commands of the guide

Scenario: K37-AC19 Nothing stays, and nothing is private
  When the proof ends, also after a failure
  Then its containers, networks, volumes, and images are gone, and those of other projects did not change
  And no file of this repository has a name, an address, or a realm of a private server
```

## Proof

The tests of the files, the migration, and the projects are in `mise run verify`. They need no new container. The other
criteria are in `mise run verify:server`, which is not a part of `verify`, because it takes many minutes. Each test has
its identifier in its name.

- Version 2 of the proof is the same image with one invented migration more.
- No image goes to a registry, also not to a local one. So the proof names an image with its local `sha256:...`.
- The proxy and the programs of the proof are not a part of a deploy. The evidence names their versions separately.
- `linux/arm64` gets the full proof. `linux/amd64` runs on an emulator, and gets only K37-AC1.
- `evidence/k37/NOTES.md` gets the results, the versions with their dates and advisories, the size of the image, and
  the measured memory. The sign-in and the page Computers through the proxy are checked in a real browser, at 1280 and
  375 pixels.

Rebase on `main` after the release of #74, before the long proof. Read the settings and the rules of K36 again then.
