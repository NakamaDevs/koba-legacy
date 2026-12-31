# K118: A virtual machine for an environment

Issues: [#118](https://github.com/NakamaDevs/koba/issues/118) and
[#226](https://github.com/NakamaDevs/koba/issues/226). State: the two engines, the records, the pages, the
prepared image of a repository, the checks of step 9 in a machine, the look at the free memory and disk, the
sleep by itself, the database without Docker, the default list of hosts, and the user of the checks are done.
The open parts are in "Limits".

## Goal

An environment can be a small virtual machine with its own kernel, ports, database server and disk. Koba makes
it, shows it, lets it sleep, wakes it and removes it with its disk. A comparison can give each trial its own
machine.

## Decisions

1. **One small interface, `Koba.Sandbox.Engine`.** Its messages are fixed: create, command, sleep, wake, remove
   and list. Koba has two engines behind it, in an order of preference. The engine for a new machine is the
   first one that is installed. `config :koba, :machine_engine` selects one engine in place of the order. A
   machine stays with the engine that made it, and the page says which engines are installed.
2. **The first engine is smolvm, `Koba.Sandbox.Smolvm`.** The owner decided this on 2026-12-30, after Tart
   was built and measured: Tart is too large, and the first engine must be a light machine. smolvm is the
   first candidate of #118. It runs one small Linux guest of libkrun for each machine, on a Mac with Apple
   Silicon and on Linux with KVM. It needs no administrator and no service. A new machine was ready in 1.1 to
   2.4 seconds and used about 170 MB of the memory of the host. Apple `container` and krunvm were the other
   candidates. `evidence/gh118/NOTES.md` has the comparison.
3. **The second engine is Tart, `Koba.Sandbox.Tart`.** It stays because it can give a macOS guest, which
   some flows need. Koba makes only Linux guests with it now. It gives one guest of Apple Virtualization for
   each machine, and a new machine is a copy-on-write clone of the image. A container is not an engine here,
   because it has no kernel of its own.
4. **Each engine has its image.** For smolvm it is `config :koba, :smolvm_image`, a container image of a
   registry, and without the setting it is `ubuntu:24.04`. For Tart it is `config :koba, :machine_image`. It
   must have the Tart Guest Agent, because Koba runs each command with `tart exec`. Without the setting, it
   is `ghcr.io/cirruslabs/ubuntu:latest`.
5. **A sleep of smolvm is a pause.** It saves the memory and the disk, and then the host has no process of
   the machine. A wake continues the programs of the guest. A sleep of Tart stops the Linux guest.
6. **The network of a smolvm guest can have a list of permitted hosts,** `config :koba, :machine_hosts`.
   With an empty list, it has no network. The list is fixed when Koba makes the machine. Without the
   setting, a machine from the base image reaches all hosts, and a machine from a prepared image gets the
   list of decision 21. Tart has no list.
7. **Each machine has one line in `work_environments`,** with `engine`, `state`, `used_at` and `memory_mib`.
   Koba makes the line before the machine. The states are `ready`, `works` and `sleeps`. A removed machine has
   no line. The line stays when the engine could not remove the machine.
8. **Koba mounts no folder of the owner in the guest,** and gives it no variable of Koba. So a command there
   reads no key of the owner.
9. **Koba finds what has no line:** a machine of each installed engine with a name that starts with `koba-`, and a folder
   in `~/.koba/tmp`. The page offers to remove each one. Nothing goes away by itself.
10. **The page Computers shows the environments of this computer,** with the buttons create, sleep, wake and
   remove. The actions `environment_create`, `environment_sleep`, `environment_wake`, `environment_remove`
   and `environment_leftover_remove` do the same for the command and MCP. A removal needs `confirm`.
11. **A server makes no machine.** It refuses the buttons and the actions, as it refuses each start of a program.
12. **The page Comparisons offers the first installed engine.** `Koba.Sandbox.MachineTrial` makes one
   machine for each trial, copies the files of the revision into it, runs the test plan two times, measures
   sleep and wake, and removes the machine.

13. **A repository has a prepared image, `Koba.Sandbox.Images`, for smolvm.** It has the base image, mise, the
   tools of `mise.toml` and `mise.lock`, and PostgreSQL when a Compose file of the repository has a service
   with an image `postgres:VERSION`. The guest then has one server for each port that the Compose file gives
   to the computer, with the same port, user and password. `koba-services` in the guest starts them. Koba
   reads these files from a revision of Git. The key of an image is a hash of the base image, the version of
   mise, the table `[tools]`, `mise.lock`, the servers, and the version of the build script. So Koba builds an
   image one time, and again only when an input changes.
   The image also has the programs `lsof` and `jq`, and on Ubuntu the stable Git of the Git maintainers of
   Ubuntu, because the Git of a release can be years old.
14. **The build has the open network. A machine from the image has only the list of hosts.** The build is a
   machine of smolvm with the name `koba-image-KEY`. Koba runs the setup in it, stops it, packs it with
   `smolvm pack create --from-vm`, and removes it. The image is the file
   `~/.koba/images/NAME-KEY.smolmachine`, with a record `NAME-KEY.json` that has its size, the disk of a new
   machine, and the time of the build. The page Computers lists the images, and the action
   `environment_image_remove` removes one. It needs `confirm`.
15. **A trial of a comparison uses the image.** `MachineTrial.prepare/2` makes the image ready before the
   first trial, so a build is not in the time of a trial. The revision goes into the guest as a pack of Git,
   with its history, and Koba writes nothing in the clone.
16. **The check commands of step 9 can run in the machine of the ticket, `Koba.Sandbox.TicketMachine`.**
   The setting `checks_place` is `host` or `machine`. Without a change it is `host`, and nothing changes.
   With `machine`, Koba makes one machine for the ticket at its first step 9, from the image, with 4
   processors and 4096 MiB. It puts the revision of the worktree in, starts the services, and runs each
   command. The program of the step gets the results in `recorded`, as from the workflow of the checks (#140),
   so it does not run them again. Then the machine sleeps. The next step 9 wakes it, and its build files are
   there. A change without a commit, a step on another computer, or a failed build of the image sends the
   checks to the computer of Koba, and the message of the run says why.
17. **The end of a ticket removes its machine.** When a run gets the state `done` or `stopped`, Koba removes
   the machine of its steps and its line. A failed run keeps its machine asleep, so the owner can continue.
   A newer run of the same ticket takes the machine.
18. **Koba looks at the free memory and the free disk before it makes a machine.** A new machine needs its
   memory and a reserve, and the disk of a machine from its image and a reserve. The reserves are the
   settings `machine_memory_reserve` (4096 MiB) and `machine_disk_reserve` (10240 MiB). Without the room,
   Koba makes no machine. A step waits and looks again each 15 seconds, and the run and the page Computers
   say "Koba waits for free memory" or "Koba waits for free disk" with the numbers. A computer that gives no
   number counts as free.
19. **A machine without work sleeps by itself.** The setting `machine_idle` has the minutes, 10 without a
   change, and 0 is never. The queue server looks each 15 seconds with two small reads of the database. A machine
   in the state `works` stays awake. The next command wakes the machine.
20. **The action `environment_settings` and a form on the page Computers** change `checks`,
   `memory_reserve`, `disk_reserve` and `idle`.
21. **A machine from a prepared image never has the open network. `Koba.Sandbox.Hosts` gives its list.**
   Koba takes the first list that exists: `machine_hosts` of the repository in `koba.json`, then
   `config :koba, :machine_hosts`, then the default list. The default list is in this module only, with the
   reason for each host: `hex.pm`, `repo.hex.pm`, `builds.hex.pm`, `github.com`, `codeload.github.com`,
   `release-assets.githubusercontent.com`, `objects.githubusercontent.com`, `raw.githubusercontent.com`,
   `api.github.com`, `registry.npmjs.org`, `mise.jdx.dev` and `mise-versions.jdx.dev`. An empty list in
   `koba.json` gives no network. Only the build of an image has the open network.

   ```json
   {"repository": "owner/name", "machine_hosts": ["hex.pm", "repo.hex.pm", "github.com"]}
   ```
22. **The database of the checks starts with and without Docker.** The task `db:start` of this repository
   runs `scripts/db_start.pl`. The script reads the services with PostgreSQL from `compose.yaml`, and asks
   each server on `127.0.0.1` and its port with the first message of the protocol and the user. When all
   servers answer, it starts nothing. Only when one does not answer, it runs `docker compose up -d --wait`,
   as before. The guest has its own PostgreSQL on the same ports, so the tasks `verify:test`,
   `verify:related` and `checks:test` work there. Without Docker, `scripts/test_run.pl` removes the
   databases of a run with the `psql` of the computer. `scripts/related.pl` gets the packages first when a
   copy has no folder `deps`.
23. **The guest knows where the branch left the default branch of the server.** The guest has no server of
   Git. `Koba.Sandbox.Machines.put/3` writes the commit of this place in the guest under the name of the
   branch, for example `origin/main`. So a check that compares with this branch, for example
   `mise run verify:related`, finds the same changed files as in the worktree.

24. **The checks in the guest run as the user `koba`, and not as `root`.** `root` reads each file, so a
   check of a file that nobody can read gives another result there than on the computer of a developer.
   The image has this user, the tools of mise in its folder, and the program `koba-user` that runs a
   command as this user. `Koba.Sandbox.Machines.as_user/1` puts `koba-user` before the command that puts
   the revision in, before each check command, and before the plan of a trial. A machine without this
   program, for example one of Tart, runs the command as before. The services start as `root`.
25. **Koba looks for the program of a step in the search path of the step.** The check before a start of
   a headless step, `Koba.Work.Profiles.ready/3`, used the search path of Koba itself. So a test with a
   false program `claude` passed only on a computer that also has the real program.
26. **A test that needs Docker has the tag `docker`.** `test/test_helper.exs` excludes this tag on a
   computer without the program `docker`, for example in the guest. The result of such a test is
   `excluded` there, so it proves no criterion there.

## Limits

- Tart suspends only a macOS guest. So its sleep stops the Linux guest: its memory and its processor time are
  free, and its disk stays. A wake starts it again from the disk. The programs of the guest do not go on.
  smolvm does not have this limit.
- The network of a Tart guest has no list of permitted hosts. A machine of smolvm from the base image, as
  the button of the page makes it, reaches all hosts without `config :koba, :machine_hosts`.
- A machine of smolvm that sleeps keeps its saved memory on the disk. The time and the space of a sleep grow
  with the used memory. This was measured only with a small guest.
- A new machine of smolvm is a copy of the prepared image, 128 MB with the default image, and not a
  copy-on-write clone. smolvm can branch a machine that runs, and Koba does not use it yet.
- Koba makes no macOS guest yet. This is the reason for the second engine, and it is open.
- smolvm was installed and measured on one Mac only, in the release 1.45.0. Koba does not install it.
- Only smolvm has prepared images. A machine of Tart has no mise and no PostgreSQL. The base image must
  have `apt-get`.
- The guest has no Docker, so a task that starts a container cannot work there. The database of the checks
  of this repository does not need it (decision 22).
- In this repository, the check of step 9, `mise run verify:related`, passed in a real machine for a small
  change. `checks:setup`, `checks:secrets`, `checks:static`, `checks:assets` and the complete tests,
  `checks:test`, passed there too: 2246 tests passed, and 6 were excluded. `evidence/gh118/NOTES.md`,
  part 5, has the causes of the earlier failures and the times.
- 6 tests do not run in the guest. 5 tests of `test/koba/server_files_test.exs` need `docker compose config`
  (tag `docker`), and 1 test of `test/koba/sandbox_qemu_test.exs` needs `/usr/bin/sandbox-exec` of macOS
  (tag `macos`). So `checks:specs` does not pass in the guest: K37-AC1, K37-AC6 and K37-AC7 have no proof
  there. A change that asks for `checks:specs` or for `mise run checks` fails in a machine.
- The image has the packages `lsof` and `jq` for each repository, because the tests of this repository need
  them. A repository cannot name its own packages for the image.
- The newer Git comes only to a guest with Ubuntu. The key of its package source is a fingerprint in
  `Koba.Sandbox.Images`.
- The whole seconds of the processor time of `ps` on Linux fail no test. The watch of a command,
  `priv/work/claude.pl`, did not change, and no real agent ran on Linux.
- Only the check commands of step 9 run in a machine. The session of an agent, and each other step, works in
  the worktree. Rex shows no tab of a machine.
- The checks in a machine run one after the other, and a failed check has no second attempt there.
- Each host of the list of a machine must have an address when Koba makes the machine, and smolvm permits a
  full name only. A repository whose packages come from another host needs its own list in `koba.json`.
- `origin/main` in the guest is the place where the branch left it, and not the newest commit of the server.
- smolvm keeps one extracted copy of each image in its cache, 1.2 GB for this repository. On macOS, smolvm
  has no command that removes it, and the removal of an image in Koba leaves it there.
- The pack of Git has the full history of the revision at each step.
- A failed, ended or interrupted run keeps its machine until the owner removes it or continues the ticket.
- A ticket that waits for memory or disk waits until the time limit of the step. Then the checks run on the
  computer of Koba.
- Koba does not look at the free memory before it wakes a machine.
- A machine is on the computer of Koba only. smolvm also runs on Linux with KVM, and this was not tried.
- A copy of production data is not a part of this change.

## Criteria

```gherkin
Scenario: K118-AC1 Create
  When Koba makes a machine for a ticket
  Then the machine is a clone of the image with the limits of the request
  And `work_environments` has one line for it with the name of the engine

Scenario: K118-AC2 Command, sleep, wake and remove
  Then a command runs in the machine
  And a machine that sleeps wakes for a command
  And a removed machine has no line

Scenario: K118-AC7 Without a line
  Given a machine or a temporary folder that no line has
  Then Koba lists it and removes it only when the owner asks

Scenario: K118-AC11 The page Computers
  Then the page lists each environment with its state
  And the buttons create, sleep, wake and remove work

Scenario: K118-AC12 No engine
  Given a computer without the program of the engine
  Then the page says so and makes nothing
  And the page Comparisons does not offer the engine

Scenario: K118-AC14 The light engine is the first one
  Given a computer with smolvm and Tart
  Then a new machine is a machine of smolvm
  And a sleep is a pause, and a command resumes the machine
  And the page names the two installed engines

Scenario: K118-AC15 The list of hosts
  Given `config :koba, :machine_hosts` with a list
  Then a new machine of smolvm permits only these hosts
  And an empty list gives no network

Scenario: K118-AC16 A machine stays with its engine
  Given a machine of Tart and a machine of smolvm
  Then each command, sleep, wake and removal goes to the engine of the machine
  And a machine without a line is found in each engine

Scenario: K118-AC17 A failed start
  Then a failed start of smolvm leaves no line and no machine
```

```gherkin
Scenario: K118-AC18 The image of a repository
  Given a revision with mise.toml, mise.lock and a Compose file with PostgreSQL
  Then Koba builds one image with the open network, and keeps its file, its size and its record
  And the same inputs build nothing, and a change of a tool builds a new image
  And the tools of the image belong to the user of the checks, and Git comes from its newer package source
  And the owner can remove an image

Scenario: K118-AC19 A machine from the image
  Then the machine comes from the file of the image
  And it has only the hosts of the list

Scenario: K118-AC20 A trial in a machine from the image
  Then the image is ready before the first trial
  And the revision goes in with its history, and the services start before the plan

Scenario: K118-AC21 The checks of step 9 in the machine of the ticket
  Given the setting `machine`
  Then the first step 9 makes one machine for the ticket, and each command runs in it
  And each command runs as the user of the checks, and not as root
  And the program of the step gets each result, and the machine sleeps
  And the next step wakes the same machine
  And without the setting, nothing changes

Scenario: K118-AC22 The end of a ticket
  When a run is done or stopped
  Then its machine and its line are gone, and no other machine goes away

Scenario: K118-AC23 Not enough memory or disk
  Then Koba makes no machine, and the message names what is missing
  And a step waits, and the page and the ticket say for what

Scenario: K118-AC24 Sleep by itself
  Given a machine without work for the idle time
  Then it sleeps, and a machine that works stays awake
  And the next command wakes it

Scenario: K118-AC25 The page Computers
  Then the page shows the tickets that wait, the images, and the settings of the machines

Scenario: K118-AC26 The database without Docker
  Given PostgreSQL that answers on the port of the Compose file
  Then the start of the database starts nothing
  And a program on the port that is not PostgreSQL does not count, and Docker starts the service

Scenario: K118-AC27 The hosts of a machine from an image
  Given no list in `koba.json` and no setting
  Then the machine has the default list, and never the open network
  And a list of the repository in `koba.json` takes the place of the default list
  And `koba.json` refuses a text that is not the name of a host

Scenario: K118-AC28 The default branch in the guest
  Given a clone with the default branch of its server
  Then the guest gets the commit where the revision left this branch, under the name of the branch
```

## Evidence

`evidence/gh118/NOTES.md` has the measured numbers of the real runs of the two engines, a table that
compares them, the real checks of step 9 in a machine (part 4), and the complete tests in a machine
(part 5). The tests use a false program in place of `tart` and of `smolvm`, so no test starts a machine.
