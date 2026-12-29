# K86: Put a release in the queue

Issue: [#158](https://github.com/NakamaDevs/koba/issues/158). Release: not decided. State: in work.

## Goal

The owner puts a release of a repository in the queue, without a ticket and without an agent. A program checks, builds,
and publishes the finished work, and then updates the version on this computer. For a project without users, Koba can
add this task by itself.

## Words

- A **release task** is a line of the queue ([K54](k54-queue-of-tickets.md)) for one repository, without a ticket.
- The **local version** is the built program that works on this computer.
- **Unreleased work** is a line under `## [Unreleased]` in `CHANGELOG.md` of the default branch on the server.

## Decisions

**The task**

1. **A line of the queue has a kind: a ticket or a release.** The order, "today, this week, later", "Next", and the pause
   are the same for both. A release task has no "after #N". A repository has at most one release task that waits.
2. **The page, the command, the API, and MCP can add, move, and remove it,** with new actions of
   [K84](k84-act-through-mcp.md). A release leaves this computer, so a program must send `confirm: true` to add it.
   Without it, nothing occurs, and the text says what would occur. An agent that Koba started cannot use it.
3. **A program does the parts in this order.** The task stops at the first part that fails.

   | Part | What it does |
   |---|---|
   | Version | Makes the version commit on the newest default branch of the server |
   | Check | Runs the complete check of the repository, one time, on this commit |
   | Build | Builds this commit |
   | Push | Pushes this commit and its tag together, so the server takes both or none |
   | Release on GitHub | Makes the release with the notes of the changelog |
   | Local update | Changes the local version to this build, and asks it for its number |

4. **Each part has its state, time, and log on the page.** With the place Rex, each part also has its own tab. A part that
   the repository does not have is "not needed".
5. **"Try again" goes on with the part that failed.** Each part first looks if it is already done. Before the push, a task
   whose default branch changed starts again with the part Version.
6. **The task works in its own worktree,** and not in the clone of the owner. The worktree goes away when the task is done.

**The version**

7. **The changelog gives the number.** With `### Added`, the second number goes up. Without it, the third one does. From
   `1.0.0` on, `### Removed` makes the first number go up. The lines go to the new version with the date of today.
8. **Without unreleased work, the task ends as "nothing to release".** It makes no commit and no tag.

**The commands of the repository**

9. **`.koba/release.md` has the commands, one in each line.** Koba reads it from the default branch of the server, as in
   [K19](k19-instruction-files.md). So an unfinished change cannot replace a command. Without the file, the page refuses
   the task and says what the file needs.

   | Line | What it is | Necessary |
   |---|---|---|
   | `Version:` | A file with the version. The line can occur more than once | Yes |
   | `Check:` | The complete check | Yes |
   | `Build:` | Builds the commit, and changes nothing that works | With `Update:` |
   | `Update:` | Changes the local version to the build. It never builds | No |
   | `Running:` | Prints only the number of the version that answers now | With `Update:` |
   | `Back:` | Goes to the version before, with its data | With `Update:` |
   | `Users: none` | Says that the project has no users and no deployment to a server | For the automatic mode |

   Another name, or a missing necessary line, is an error with its text. Each command gets
   the commit in `KOBA_COMMIT` and the number in `KOBA_VERSION`.
10. **A command says its result with its status.** 0 is done. 10 is only for `Update:`: it cannot change the version now,
    and changed nothing. Each other status is a failure.
11. **A repository without `Update:` ends after the release on GitHub.**

**The local version**

12. **The task is done only when `Running:` prints the new number.** If it prints the number from before, `Update:` already
    went back by itself, and the task does not run `Back:`. In each other case, the task runs `Back:` one time, and
    `Running:` must print the number from before. The task then failed. It says why, that the release is public, and
    which version works now. If the way back also fails, the page says this first.
13. **For Koba, `scripts/local.pl` gets a command that only builds.** It takes a commit that is not on the server yet. The
    update refuses when the build of this commit is missing. `mise run local:update` stays the same for the owner.
14. **The update of Koba does not end work.** It uses the check of [K56](k56-restart-check.md). While a restart would end
    work, the part waits, says for which work, and tries again. The release is already public then.
15. **The program of a release task goes on without Koba,** as in [K48](k48-durable-steps.md). It writes each result to its
    folder. The new Koba reads the folder, finds the task that caused the restart, and ends it. Agents in Rex go on, and
    the queue keeps its state. The release task itself does not count as work at risk.

**One release at a time**

16. **One lock for each repository.** A release task has it from Version to the release on GitHub. Steps 12 and 16 of a
    ticket take the same lock, so they wait and say why.
17. **Step 16 makes no second release for the same work.** When a release already has the commit of the ticket, step 16 is
    done with that version. When a release task waits, or the repository is automatic, step 16 waits for the
    release that has its commit. In all other cases, it works as before.
18. **A push of a person can still be first.** Then the server refuses the push of the task, and nothing is public. The task
    starts again with Version, at most two times.

**Automatic**

19. **The owner selects "Never" or "When there is unreleased work" for each repository.** The default is "Never". The page
    says: "Koba releases finished work by itself. It asks nobody, the release is public, and the version on this computer
    changes."
20. **Only the page can turn it on.** It is a permission for all later releases, so K84 decision 6 applies. A program can
    turn it off and read it.
21. **The automatic mode adds one task for today.** More finished work joins the task that waits. Work that comes after
    the task started goes to the next one. The queue still must be on.
22. **After a failure, the automatic mode adds no task until the default branch has a new commit.** The failed task stays,
    with "Try again".
23. **Koba refuses the automatic mode, with the reason,** when one of these is true:
    - `.koba/release.md` is missing, has an error, or has no `Users: none`;
    - the root or a part has a file for step 17 (a deployment) or step 18 (an approval of a store);
    - `.nakama/delivery.json` asks for an approval.

    Koba looks again before each automatic task. If the answer changed, it adds nothing, and the page says why.

**The queue**

24. **A release task takes one place of the computer in Check and Build.** It does not take the place of its repository, so
    a ticket can work on its own branch. The limit of the cost does not stop it, because no agent works. A
    failure counts for the three failures of K54.

## Limits

- Until [#155](https://github.com/NakamaDevs/koba/issues/155) is done, a `pre-push` hook can run the check a second time.
  The task never goes around the hook.
- A public release stays public when the local update fails. The next release corrects it.
- `Users: none` is the word of the owner. Koba cannot see each deployment that a tag starts.
- `Back:` of Koba restores the backup from directly before the update. The present database stays with another name.
  K51 decision 9 still refuses this while a durable headless step is open. Koba then stays stopped, and the log says so.
- A server (K36) has no queue, so it has no release task.
- The destinations of [#142](https://github.com/NakamaDevs/koba/issues/142) and the timeline of
  [#151](https://github.com/NakamaDevs/koba/issues/151) are not a part of this spec.

## Criteria

```gherkin
Scenario: K86-AC1 The four ways
  When the page, the command, the API, or MCP adds, moves, and removes a release task
  Then the queue is the same for each way, and no ticket and no agent is necessary

Scenario: K86-AC2 A confirmation
  Then a program without confirm, and an agent that Koba started, add no release task

Scenario: K86-AC3 The order of the parts
  When a release task works
  Then Version, Check, Build, Push, Release on GitHub, and Local update run in this order
  And the page shows the state, the time, and the log of each one

Scenario: K86-AC4 The version
  Given unreleased work with "Added", and unreleased work with only "Fixed"
  Then the second number goes up for the first one, and the third number for the other one
  And the lines are under the new version in the version commit

Scenario: K86-AC5 Nothing to release
  Given no unreleased work
  Then the task ends without a commit, a tag, and a release

Scenario: K86-AC6 One commit
  Then the check, the build, the tag, and the release have the same commit
  And the local update uses this build, and does not build

Scenario: K86-AC7 A red check
  When the check fails
  Then there is no build, push, tag, or release, and the local version stays

Scenario: K86-AC8 A build that fails
  When the build fails
  Then there is no push, tag, or release, and the local version stays

Scenario: K86-AC9 The commands of the repository
  Then the commands come from the default branch of the server
  And a missing file, an unknown line, or a missing necessary line refuses the task with a reason

Scenario: K86-AC10 No local version
  Given a repository without "Update"
  Then the task is done after the release on GitHub

Scenario: K86-AC11 The new number
  Then the task is done only after the local version answers with the new number

Scenario: K86-AC12 The way back
  When the local version does not answer with the new number
  Then the version before works again
  And the task failed, with the reason and the version that works

Scenario: K86-AC13 Automatic is a choice of the owner
  Then each repository starts with "Never"
  And only the page can select automatic, and it says in plain words what this does

Scenario: K86-AC14 One automatic task
  Given an automatic repository
  When two tickets finish before the release starts
  Then the queue has one release task

Scenario: K86-AC15 Automatic is refused
  Given a repository with a deployment, with an approval, or without "Users: none"
  Then Koba refuses the automatic mode and says why

Scenario: K86-AC16 After a failure
  When an automatic release fails
  Then Koba adds no new task until the default branch has a new commit

Scenario: K86-AC17 Koba updates itself
  When a release task restarts Koba
  Then agents in Rex go on, and the queue continues
  And the new Koba ends the task correctly

Scenario: K86-AC18 Work at risk
  Given work that a restart would end
  Then the local update waits and says for which work, and it goes on after this work

Scenario: K86-AC19 One release at a time
  Then two releases, or a release and step 12 or 16 of a ticket, never work at the same time in one repository

Scenario: K86-AC20 No second release
  Given a ticket whose work is in a release, or in a release task that waits
  Then its step 16 makes no other release, and ends with the version that has its commit

Scenario: K86-AC21 Try again
  When a task failed after the push and the owner selects "Try again"
  Then it goes on with the failed part, and makes no second tag or release

Scenario: K86-AC22 A push that is first
  When the default branch changes before the push of the task
  Then nothing of the old version commit is public, and the task starts again with Version
```

## Proof

The tests have the identifiers in their names. They use synthetic repositories, a local Git server, a false `gh`, and a
folder of their own for the local version. No test makes a real release or restarts the real Koba. The page on a computer
and on a phone is in `evidence/k86/`. The first real release occurs after the integration of this ticket.

## Plan

Each change starts with its tests, and they fail first. After each change, all tests of its files are green. Koba can
work after each change, because nothing starts a release task before change 7. The commits say `Refs #158`.

### How it works

- **The data.** `work_queue` gets `kind`, "ticket" or "release". The new table `work_releases` has one row for each task:
  the line, the state, the commit, the version, the parts with state and time, the commit that failed, and the number of
  starts. The new table `release_settings` has the automatic mode of a repository. The migration only adds. A release
  that waits has the number `release`, so the present unique index permits only one. At its start, it gets
  `release-ID`, and the next one can wait.
- **One program for each part.** `Koba.Releases.Server` starts `priv/work/release.pl PART` through `priv/work/detach.pl`, in
  `~/.koba/releases/ID/PART-N/`. So each program goes on without Koba, and a new Koba attaches to the folder. Between
  two parts, the database says which one is next. With Rex, a tab only shows the log. When a person closes the tab, the
  program goes on.
- **The worktree** is `~/.koba/releases/ID/tree`, detached at the default branch of the server.
- **The status of a part:** 0 is done, 10 waits (only the local update), 12 is "the default branch changed", 13 is a rule
  of the server, 14 is "nothing to release". Each other status is a failure.
- **The lock.** One function takes a PostgreSQL lock and looks at both sides: a release from Version to the release on
  GitHub, and an open attempt of step 12 or 16. The start of a part and the start of a step call it in the
  transaction that saves the start.

### The changes

The paths without a folder are in `lib/koba/`.

| # | Change | Where | Tests |
|---|---|---|---|
| 1 | Read `.koba/release.md`: the names, the necessary lines, and an error with its text. Read it from the default branch of the server, and give the reasons that refuse the automatic mode | `releases/commands.ex` (new) | `releases/commands_test`: AC9, the reasons of AC15 |
| 2 | `local.pl build COMMIT` builds a commit of this checkout that is not on the server. `switch COMMIT` never builds, and gives 10 when it cannot change now. `running` prints only the number. `update` stays the same | `scripts/local.pl`, `docs/local.md` | `local_test`: AC6, AC18, and the way back of AC12. All tests of K51 and K56 stay green |
| 3 | The programs of the parts. Version changes the changelog and the files, and makes the commit. Check and Build run the commands. Local update waits, asks for the number, and goes back | `priv/work/release.pl` (new) | `release_parts_test` (new): AC4, AC5, AC7, AC8, AC11, AC12 |
| 4 | Two new actions: one pushes the commit and the tag with `--atomic`, and one makes the release. The present `release` keeps its behavior, and shares the last part | `priv/work/action.sh`, `priv/work/release.pl` | `release_parts_test`: AC6, AC21, AC22. `program_test` stays green |
| 5 | The tables, the schemas, and the lines of the queue with a kind. All that reads the number of a line looks at the kind first. A release ignores the limit of the cost and the place of its repository | the migration, `releases/task.ex`, `releases/setting.ex`, `releases.ex` (new), `work/queue.ex`, `work/queue_line.ex` | `releases_test` (new): one line that waits, the order. `queue_test` stays green |
| 6 | The lock, and a place for Check and Build. A step 12 or 16 that waits says for which release, and it goes on after it | `releases.ex`, `work/queue.ex`, `work/heavy.ex`, `work/runner.ex` | `releases_test`: AC19. `heavy_test` stays green |
| 7 | The process that starts the parts, saves their results, and attaches after a start of Koba. "Try again" goes on with the failed part. Status 12 starts again with Version, at most two times | `releases/server.ex` (new), `releases.ex`, `application.ex`, `work/rex.ex` | `releases/server_test` (new): AC3, AC10, AC17, AC21, AC22 |
| 8 | Step 16 of a ticket: done with the version that has its commit, or it waits, or it works as before | `work/runner.ex`, `releases.ex` | `releases_step_test` (new): AC20. `runner_test` stays green |
| 9 | The automatic mode. Koba looks at the known default branch after each change of the work, and fetches an automatic repository at most each 5 minutes | `releases/automatic.ex` (new), `releases/server.ex` | `releases/automatic_test` (new): AC14, AC15, AC16 |
| 10 | The actions `release_add`, `release_move`, `release_due`, `release_again`, `release_remove`, and `release_automatic_off`. `release_add` and `release_again` need `confirm`. The page agents of the API shows the parts | `api/actions.ex`, `api/actions/releases.ex` (new), `api/actions/queue.ex`, `api/pages.ex`, `api/pages/places.ex` | `api_releases_test` (new): AC1, AC2. `api_actions_test`, `mcp_test`, and `api_pages_test`: the lists |
| 11 | The page Agents: "Add a release", the line with its parts and logs, and "Try again". Its settings have the automatic mode for each repository, with the text of decision 19 | `lib/koba_web/components/release_components.ex` (new), `queue_components.ex`, `agents_live.ex` | `agents_live_test`: AC1, AC3, AC13 |
| 12 | The commands of Koba, the rule for agents, and the texts | `.koba/release.md` (new), `AGENTS.md`, `README.md`, `CHANGELOG.md` | `releases/commands_test` reads the real file of Koba |
| 13 | The look at the page, on a computer and on a phone, and `mise run verify` | `evidence/k86/` | A real browser, with an isolated Koba and synthetic data |

### The commands of Koba

```text
Version: mix.exs
Check: mise run checks
Build: perl scripts/local.pl build "$KOBA_COMMIT"
Update: perl scripts/local.pl switch "$KOBA_COMMIT"
Running: perl scripts/local.pl running
Back: perl scripts/local.pl back --yes
Users: none
```

`mise run checks` gets the packages first, and a new worktree has none. No task of `mise` changes.

### Traps

- **`update` can go back by itself.** Without a new migration, `change` in `local.pl` starts the version before and removes
  it from the history. A `Back:` after this would go one version too far. So the task asks `Running:` first.
- **`back` refuses while a durable headless step is open and the database is newer.** So `switch` gives 10 when the
  build has a new migration and such a step is open. A step can still start between this look and the change.
  Then Koba can stay stopped, and the log says so.
- **The keeper is a terminal of the owner.** Without it, `switch` fails and changes nothing, because nothing can answer.
- **`clean` in `local.pl` removes old versions.** The build of a task that waits must stay, so `switch` refuses a
  missing build, and "Try again" goes on with Build in this case.
- **The variables of the present Koba** must not go to the programs. Use `Work.environment/0`, as the steps do.
- **The `pre-push` hook of Koba** runs `mise run verify` in the part Push. This part has no place of the computer, and it needs
  the time limit of the check.
- **A pull request that waits for a person** keeps step 12 open, so a release of this repository waits too. It says for
  which ticket.
- **When an automatic release failed, step 16 continues to wait.** Its text names the failed release, and "Try again" or a new
  commit lets it go on.

### How to test

- During a change: `mix test FILE` for its files. At the end, `mix precommit` and one `mise run verify`.
- The Git server, `gh`, `mise`, Docker, and the local version are false programs in a folder of the test. The present
  helpers `ProgramFixture`, `GitFixture`, and `AgentFixture` have most of them.
- AC17 stops the process of the releases while a program works, starts it again, and looks for one start in the log.
- No test uses the real folder `~/.koba`, the real port, or the real server.
