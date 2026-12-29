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

## When something does not work

- `mise run local:status` shows the version that works, the ones before, and their backups.
- The log is in the terminal of `mise run local:start`.
- "Another Koba uses this database": stop the other Koba first. A development copy with the same database also counts.
- After an error, Koba starts again by itself, at most 5 times. Then use `mise run local:start`.
- The backups are in `~/.koba/local/backups`. No command removes them, so remove old ones by hand. Also remove an old
  database `koba_dev_before_...` by hand when you do not need it.
