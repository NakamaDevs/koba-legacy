# K51: Run Koba as a built release, with a fast restart

Issue: [#71](https://github.com/NakamaDevs/koba/issues/71). Release: `v0.31.0`. State: in work.

## Goal

The owner updates and restarts the Koba of their computer in seconds, also while tickets work. A change in the
repository does not change the Koba that works. One command goes back.

## Words

- The **folder** is `~/.koba/local`, or the value of `KOBA_LOCAL`.
- A **version** is a built release in `versions/` of the folder. Its name has the version and the commit, for example
  `0.29.0-0df7243`.
- The **keeper** is the program that the owner starts with `mise run local:start`. It starts Koba and starts it again.

## Decisions

**The build**

1. **A new Mix environment, `local`.** It is a build without code reload, and it listens only on `127.0.0.1`. The build
   for a server (`prod`, K36 and K37) and its rules do not change. The release works with its own Erlang.
2. **`mise run local:update` builds the newest release tag,** or the version that the owner names. It builds in its own
   clone, `source/` in the folder, while the old Koba works. The build keeps its compiled packages, so the next one is
   faster. A build that fails changes nothing.
3. **The new version looks at the database before the old one stops.** It says which migrations are new, and which work
   a restart ends. It changes nothing in this step. If the look fails, the old version goes on.

**The change**

4. **The update does not wait for agents.** Agents in Rex go on without Koba, and Koba finds them again. The command
   shows the work that a restart ends today, and asks the owner. `--yes` answers this question before. Without a terminal
   and without `--yes`, it stops, and nothing changed. The work is:

   | Work | What happens |
   |---|---|
   | A headless step of a run with steps, of Claude or a program | It ends. The new Koba starts the step again |
   | A headless agent with one conversation | It ends. The owner sends a message to go on |
   | A review of the page Tasks | It ends, and the page shows "interrupted". What waits in its queue goes away |
   | A plan that Koba writes | It ends. The owner tries again |
   | A draft that Koba adds to a tracker | It can be there already. The owner looks in the tracker first |

   A headless step of a run with `engine = 'flow'` ([#100](https://github.com/NakamaDevs/koba/issues/100)) goes on, so it
   is not in this list.
5. **The order of the change is: stop, backup, migrations, start.** The backup and the migrations occur only when there
   are new migrations. Koba is stopped then, so the backup is complete. The file is in `backups/` of the folder, and the
   command shows its path. No command of Koba removes a backup.
6. **Koba stops with SIGTERM,** and with SIGKILL after 10 seconds. The command ends only the process of Koba. Then it
   waits at most 3 seconds for the programs that end with Koba (`priv/run.pl`), so that a step does not work two times.
7. **The new version is good** when its first page answers with its version, and when it still answers 5 seconds later.
   The command shows the measured time without an answer. The limit for the first answer is 60 seconds.
8. **If it is not good and no migration ran, the version before starts again by itself.** If a migration ran, Koba stays
   stopped, and the text says so and gives the command to go back. The command changes nothing more by itself.
9. **`mise run local:back` goes to the version before.** If the database is newer than this version, it uses the backup
   from before the update. It says from which time the data is, and asks. First it makes a backup of the present data.
   It restores into a new database, and then it changes the names. The present database stays with another name, so
   nothing goes away. It refuses this while a headless step with `engine = 'flow'` is open, because the old version
   would start this step a second time.

**The start**

10. **The keeper stays during an update,** so its terminal and the token of 1Password stay. 1Password asks one time, at
    the start of the keeper. Ctrl-C ends the keeper and Koba.
11. **The keeper has the same rules as `scripts/server.sh`** ([#105](https://github.com/NakamaDevs/koba/issues/105)):
    status 0 starts nothing. Another status starts Koba again after 2, 4, 8, 16, and 32 seconds, at most 5 times. After
    10 minutes of work, the count starts again.
12. **Two copies of Koba never use one database.** Koba takes a lock of PostgreSQL before it starts its first part. If
    another Koba has it, the new one stops with a clear text. If the database does not answer, Koba waits for it. This is also true for a development copy. When the
    connection of the lock ends later, Koba takes it again and goes on. A server (K36) does not have this lock yet.
13. **The settings are in `settings` of the folder,** which only the owner can read. The first command makes this file:
    a random `SECRET_KEY_BASE`, the workspace folder, and the settings of Koba from the environment. From
    `OSHABERI_API_TOKEN` it copies only a reference to 1Password. It copies no other key and names what it leaves out.
    A value in this file wins over the environment. No key is an argument or a line of a log.
14. **Each page shows the version** at its end. A development copy says so.
15. The folder keeps the version that works, the one before, and the newest other one. The command removes older ones.

## Later

- A start at the login of the computer (launchd). It needs a decision of the owner.
- A button for the update in the page.
- The lock of decision 12 for a server.
- A log file. Now the log is in the terminal of the keeper.
- Hot upgrades and two versions at the same time are not a goal. See the issue.

## Criteria

- **K51-AC1** A change in the checkout does not change the Koba that works.
- **K51-AC2** A build that fails changes nothing, and the old Koba goes on.
- **K51-AC3** The time without an answer is measured before and after. The target is less than 10 seconds.
- **K51-AC4** A backup is made before a migration, and the command shows its path. Without a good backup, no migration runs.
- **K51-AC5** The command shows exactly the work of decision 4, and does nothing without a yes. It does not wait for Rex.
- **K51-AC6** A new version that does not answer goes back by itself without a migration, and not after a migration.
- **K51-AC7** `local:back` restores the version before, with its data, and removes no data.
- **K51-AC8** A second Koba with the same database does not start.
- **K51-AC9** Only the owner can read the settings and the backups. No text of a command has the secret.
- **K51-AC10** The release listens on `127.0.0.1` with the same port, and has no code reload.
- **K51-AC11** Each page shows the version.
- **K51-AC12** In a development copy, a changed page or style loads again in the browser.
- **K51-AC13** The keeper starts Koba again after an error, with the pauses of decision 11.
- **K51-AC14** The guide tells how to install, update, and go back.
