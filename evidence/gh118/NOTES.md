# #118: measured numbers of the engines

Date: 2026-12-30. One kind of computer only. The first part is the engine Tart. The second part is the engine
smolvm, which the owner asked for on the same day, and a table that compares the two. The third part is the
prepared image of this repository, and real checks in a machine from it. The fourth part is the check
commands of step 9 of this repository in the machine of a ticket.

# Part 1: the engine Tart

## The computer

- A Mac with Apple Silicon (Apple M1 Max), 10 processor cores, 64 GiB of memory, macOS 27.3.
- Tart 2.32.1. Not installed: `smolvm`, QEMU, Lima, Firecracker. Installed and not used, because their guests
  share one kernel: OrbStack 2.3.2 and Docker 29.10.2.
- Image: `ghcr.io/cirruslabs/ubuntu:latest`,
  `sha256:aea9de7faa787bb6552026acd4d822b7b42105fef992406b540616f61b9168d9`. Ubuntu with Linux 7.0.0-56 for
  aarch64. The download was 12 minutes 39 seconds, one time.
- Guest limits: 2 processors, 2048 MiB of memory, a disk of 20 GB of which 4.4 GB are used.

## What ran

The code of Koba ran each step: `Koba.Sandbox.Machines` with the engine `Koba.Sandbox.Tart` and the real
program `tart`. The database was a test database, and the record of the machine was a line in
`work_environments`. Two runs of create, command, sleep, wake and remove, and one trial of a comparison.

## Numbers

| Measure | Run 1 | Run 2 | Trial of a comparison |
|---|---|---|---|
| Create: clone, start, until the first command | 6.4 s | 6.7 s | 6.8 s |
| One short command (`uname`) | 50 ms | 119 ms | |
| Sleep (the guest stops) | 0.28 s | 0.28 s | 0.27 s |
| Wake (start from the disk, until the first command) | 6.3 s | 7.0 s | 6.8 s |
| Remove | 0.35 s | 0.37 s | |
| Used memory in the guest, without work | 311 MB | 360 MB | 292 MB |
| Memory of the machine process on the host, awake | 1.08 GB | 1.72 GB | |
| Memory of the machine process on the host, asleep | 0, no process | 0, no process | |
| Free space of the host that a new machine used | 21 MB | 366 MB, with a file of 300 MiB in the guest | |
| Free space of the host that came back after the removal | 22 MB | 333 MB | 26 MB |

- The clone of the image alone was 0.09 s and about 1 MB of the host, because it is copy-on-write.
- Run 2 wrote a file of 300 MiB in the guest before the sleep. After the wake, the file was there with
  314572800 bytes. The time of the start of the guest was new, so the programs of the guest did not go on.
- The free space of the host changed by other programs at the same time. In run 2 the difference between the
  start and the end was 32 MB.
- At the end of each run, `tart list` had no machine of Koba, and Koba found no machine without a line.

## Isolation, as seen

- `/Users` does not exist in the guest, and the guest has no variable with a token, a secret or an API key.
- The guest reached `https://example.com` (HTTP 200). So the network has no list of permitted hosts.
- `tart suspend` gave "You can only suspend macOS VMs". So the sleep of a Linux guest is a stop.

## The trial of a comparison

`Koba.Sandbox.MachineTrial` made a machine, copied the files of one revision of this repository into it, and
ran `mise run check:stories` two times. Both checks failed with the status 127: `exec: mise: not found`. The
image has no mise. This is the correct result for this image, and it is not a result of the test plan.

## Not measured

- How many machines work at the same time, and how many sleep.
- A Linux server, and another Mac.
- A full check in a machine, and a comparison of its time with the time without a machine.
- PostgreSQL in a machine.

# Part 2: the engine smolvm

The owner decided on 2026-12-30 that Tart is too large, that it stays as the second engine because it can
give a macOS guest, and that the first engine must be a light machine. The first candidate of #118 is smolvm.

## The candidates

Sources: the repository and the documentation of each project, read on 2026-12-30.

| | smolvm | krunvm | Apple `container` | Tart (for comparison) |
|---|---|---|---|---|
| Base | libkrun on Hypervisor.framework, KVM on Linux | libkrun on Hypervisor.framework, KVM on Linux | Apple Virtualization and Containerization | Apple Virtualization |
| Hosts | Mac with Apple Silicon, Linux x86_64 and arm64, Windows | Mac with Apple Silicon, Linux x86_64 and arm64 | Mac with Apple Silicon and macOS 26 only | Mac with Apple Silicon only |
| Install without root | Yes: a release archive in the home folder, or a Homebrew tap | A Homebrew tap. It also needs `buildah`, and reports say that it needs its own case-sensitive APFS volume | No: the package asks for the administrator password and writes to `/usr/local` | Yes: Homebrew |
| Service | None | None | Yes: `container system start` | None |
| Download | 48 MB | Not checked | 171 MB | 74 MB installed |
| Its own kernel for each guest | Yes | Yes | Yes | Yes |
| Start time that the project states | Less than 200 ms until a command can run, less than 1 s for a machine | "Fast boot time", no number | Less than 1 s, as reports of its announcement say | Not checked |
| Command in the guest | `smolvm machine exec --name N -- WORDS` | `krunvm start N WORDS` | `container exec N WORDS` | `tart exec N WORDS`, with an agent in the image |
| Limits | `--cpus`, `--mem`, and a list of hosts with `--allow-host` | `--cpus`, `--mem`. No list of hosts in its README | `--cpus`, `--memory`. A list of hosts: not checked | `--cpu`, `--memory`, Softnet for the network |
| Pause that keeps the programs | Yes: `pause` and `resume` save the memory | Not in its README | Not in its documentation that was read | Only for a macOS guest |
| Guests | Linux | Linux | Linux | Linux and macOS |
| Licence | Apache-2.0 | Apache-2.0 | Apache-2.0 | Fair Source |

smolvm is the selection. It is the only candidate that needs no administrator, runs on a Mac and on Linux,
keeps the programs of a paused machine, and has a list of permitted hosts. Apple `container` cannot be
installed for the current user only. The documentation of krunvm shows no pause and no list of hosts, and
krunvm was not installed or tried.

## The install

- smolvm 1.45.0 of 2026-12-22. The newer releases were less than 7 days old, and the rule of the organization
  is 7 days. The archive `smolvm-1.45.0-darwin-arm64.tar.gz` had the SHA-256
  `7f0328dabfa551dea0193de2dc4a95fbd35019dfa776bb39cc274906d5c1efb8`, the same as `checksums.sha256` of the
  release. The program is signed and notarized.
- The install script did not run. The files of the archive went to `~/.smolvm` by hand, with one link
  `~/.local/bin/smolvm`. No `sudo`, no service, and no change of a shell file or of `mise.toml`.
- On the disk: `~/.smolvm` 150 MB, `~/Library/Caches/smolvm` 295 MB (two prepared copies of the image with
  116 MB and 124 MB, and 55 MB of the guest agent), `~/Library/Application Support/smolvm` 4 MB (the database
  of the machines, and a record of use that stays on the computer).
- Image: `ubuntu:24.04` of Docker Hub, for arm64
  `sha256:90aa95dc2dc1c90f4757324b71c82f19bcafc69e46b22ac44fa3aeef7541a563`. The guest ran Linux 6.18.67, the
  kernel of smolvm. The first start downloaded the image in about 10 seconds.
- Guest limits: 2 processors, 2048 MiB of memory.

## What ran

First by hand: create, start, a command, pause, resume, stop, and delete. Then the code of Koba ran each
step: `Koba.Sandbox.Machines` with the engine `Koba.Sandbox.Smolvm` and the real program. The database was a
test database. Two runs, one trial of a comparison, and two machines for the list of hosts.

## Numbers of smolvm

| Measure | Run 1 | Run 2 | Trial of a comparison |
|---|---|---|---|
| Create: start, until the first command | 2.4 s | 1.2 s | 1.1 s |
| One short command (`uname`) | 87 ms | 90 ms | |
| Sleep (pause: the memory and the disk are saved) | 0.91 s | 2.2 s, with the file of 300 MiB | 0.92 s |
| Wake (resume, until the first command) | 0.80 s | 1.2 s | 0.76 s |
| Remove | 0.20 s | 0.14 s | |
| Used memory in the guest, without work | 51 MB | 49 MB | 71 MB |
| Memory of the machine process on the host, awake | 173 MB | 169 MB | |
| Memory of the machine process on the host, asleep | 0, no process | 0, no process | |
| Folder of a new machine on the host | 128 MB | 128 MB, and 440 MB with a file of 300 MiB | |
| Free space of the host that came back after the removal | 1 MB | 329 MB | 41 MB |

- An earlier run of the same script gave 1.9 s and 1.1 s for create, 0.92 s and 2.7 s for sleep, and 0.77 s
  and 1.3 s for wake.
- Run 2 started a program in the guest that counts one time each second, and wrote a file of 300 MiB. Before
  the sleep, the count was 5 and the guest was up for 9.2 s. After a sleep of 5 seconds and the wake, the
  count was 6, the guest was up for 19.1 s, and the file had 314572800 bytes. 3 seconds later the count was 9.
  So the programs of the guest go on.
- The free space of the host changed by other programs at the same time, more than a new machine uses. So
  the free space that a new machine used is not in the table. After each run, the folder of the machines of
  smolvm was empty.
- At the end, `smolvm machine ls` had no machine, and Koba found no machine without a line.

## Isolation of smolvm, as seen

- `/Users` does not exist in the guest. The guest has no mounted folder of the host. Its variables are
  `HOME`, `LANG`, `PATH`, `PWD` and `TERM` only, so it has no variable with a token, a secret or an API key.
- Without `config :koba, :machine_hosts`, the guest reached `example.com` (HTTP 200), `github.com` and
  `1.1.1.1`.
- With the list `["example.com"]`, the guest reached `example.com` (HTTP 200). `github.com` gave "Name or
  service not known", and `1.1.1.1` gave "Connection refused". The result was the same after a sleep and a
  wake. The list is fixed when Koba makes the machine.
- With an empty list, the guest had no network: "Temporary failure in name resolution" and "Network is
  unreachable".

## The trial of a comparison with smolvm

`Koba.Sandbox.MachineTrial` made a machine, copied the files of one revision of this repository into it, and
ran `mise run check:stories` two times. Both checks failed with the status 127: `exec: mise: not found`. The
image has no mise. This is the same result as with Tart.

## The two engines

| Measure | smolvm 1.45.0 | Tart 2.32.1 |
|---|---|---|
| Install on the disk | 150 MB | 74 MB |
| Image on the disk | 116 MB for each prepared copy | 5.1 GB |
| First download of the image | About 10 s | 12 min 39 s |
| Create, until the first command | 1.1 s to 2.4 s | 6.4 s to 6.8 s |
| One short command | 87 ms to 90 ms | 50 ms to 119 ms |
| Sleep | 0.9 s to 2.7 s, a pause | 0.27 s to 0.28 s, a stop |
| Wake, until the first command | 0.76 s to 1.3 s | 6.3 s to 7.0 s |
| Programs after a wake | They go on | They start again |
| Remove | 0.14 s to 0.20 s | 0.35 s to 0.37 s |
| Used memory in the guest, without work | 49 MB to 71 MB | 292 MB to 360 MB |
| Memory on the host, awake | 169 MB to 173 MB | 1.08 GB to 1.72 GB |
| Memory on the host, asleep | 0, no process | 0, no process |
| Disk of a new machine | 128 MB, a copy of the prepared image | About 1 MB to 21 MB, a copy-on-write clone |
| Disk of a machine that sleeps | Its disk and its saved memory | Its disk |
| List of permitted hosts | Yes | No |
| Guest reads the home folder or a variable of the host | No | No |
| Guests | Linux | Linux and macOS |
| Hosts | Mac with Apple Silicon, Linux with KVM | Mac with Apple Silicon |

The two images are not the same. The image of Tart is a full Ubuntu with its services, and the image of
smolvm is the small Ubuntu of a container. So a part of the difference in memory and disk is the image, and
not the engine.

## Not measured with smolvm

- All points of "Not measured" above.
- smolvm on Linux with KVM. Its documentation says that it runs there.
- A sleep of a machine with much used memory. The pause saves the memory, so its time and its disk grow.
- A list of hosts that changes while a machine runs. `smolvm machine update` can do it, and Koba does not
  use it.

# Part 3: the prepared image of this repository

Date: 2026-12-30, the same Mac, smolvm 1.45.0. The code of Koba ran each step: `Koba.Sandbox.Images`,
`Koba.Sandbox.Machines` and `Koba.Sandbox.MachineTrial`, with the real program. The database of Koba was a
test database. The revision was `a51172d`.

## How smolvm makes an image

smolvm starts images and does not build them. Its documentation gives one way to keep a prepared machine:
`smolvm pack create --from-vm NAME -o FILE` packs a stopped machine into `FILE.smolmachine`, and
`smolvm machine create --name NAME --from FILE.smolmachine` makes a machine from it. Koba uses this way.

## The image

- Inputs: `ubuntu:24.04`, mise `v2026.12.22` (the version of the host), the 5 tools of `mise.toml` with
  `mise.lock`, and PostgreSQL 18 on the ports 54391 and 54392, as `compose.yaml` gives them. Key:
  `b92be5e52e6fdb14`.
- In the guest: the packages `ca-certificates curl git build-essential unzip xz-utils perl`, PostgreSQL 18.7
  from the package repository of the PostgreSQL project, mise, Erlang 28.4.1 and Elixir 1.19.5 as ready
  archives (no compile), gitleaks, duckdb, prek, Hex and rebar.
- File: `~/.koba/images/nakamadevs-koba-b92be5e52e6fdb14.smolmachine`, 432533598 bytes (412 MiB), with the
  record `nakamadevs-koba-b92be5e52e6fdb14.json` next to it.
- smolvm also keeps one extracted copy of the image in its cache, 1.2 GB, in
  `~/Library/Caches/smolvm/vms/_pack-storage-seeds`. `smolvm pack prune --artifact` removes such a copy only
  on Linux.

| Measure | Number |
|---|---|
| Build of the image: machine, setup, pack, removal of the machine | 104 s |
| Of this, the setup in the guest, by hand before the code | 84 s for the packages, PostgreSQL and the tools |
| Of this, the pack | 7.9 s by hand |
| A second request for the same inputs | 0.21 s, no build |
| File of the image | 412 MiB |
| Folder of the machine of the build on the host | 1.48 GB |
| First machine from the image, until the first command | 7.9 s (6.6 s by hand). smolvm extracts the image one time |
| Each later machine from the image, until the first command | 1.5 s and 1.75 s |
| Folder of a new machine from the image on the host | 1.2 GB |

## Checks in a machine from the image, and on the host

The machine had 4 processors and 4096 MiB, and the list of hosts `hex.pm`, `github.com` and
`release-assets.githubusercontent.com`. The host has 10 cores. On the host, the same commands ran in a new
clone of the same revision, with its own test database. Both sides started without packages and without
build files.

| Step | In the machine | On the host |
|---|---|---|
| The revision goes in: a pack of Git with the history, 27 MB | 1.4 s | |
| `koba-services`: two PostgreSQL servers start | 4.8 s, and 0.19 s when they run | |
| `mix deps.get` | 15.1 s | 23.3 s |
| `mix compile` with `MIX_ENV=test`, 576 files and all packages | 110.6 s | 72.4 s |
| `mix ecto.create` and `mix ecto.migrate`, PostgreSQL of the guest on port 54392 | 3.0 s | 2.1 s |
| `mix test test/koba/sandbox_machines_test.exs`, 15 tests, 0 failures | 2.6 s, and 2.6 s again | 2.9 s, and 2.8 s again |
| `mise run check:stories` | 0.79 s | 0.9 s |
| Sleep after the compile | 7.5 s | |
| Wake, and the revision goes in again | 6.3 s | |
| Folder of the machine on the host, asleep after the compile | 3.9 GB, with the saved memory | |
| Used disk in the guest after the compile | 1.6 GB | |
| Remove | 0.93 s | |

- After the sleep and the wake, PostgreSQL of the guest answered, and the test database was there. So the
  programs of the guest went on.
- With the list of hosts, the guest reached `https://hex.pm` (HTTP 200), and `example.com` had no address.
  `/Users` does not exist in the guest.
- A first try had only `hex.pm` and `github.com` in the list. The compile failed, because two packages
  download a ready library from `release-assets.githubusercontent.com`. `githubusercontent.com` alone is not
  possible in the list: smolvm needs an address for each host when it makes the machine.
- The compile is 1.5 times slower in the machine. The machine had 4 processors, and the host has 10 cores.
  This was not measured with the same number of processors.

## The trial of a comparison, from the image

`Koba.Sandbox.MachineTrial` ran one trial with the plan `mise run check:stories`. The result was `passed`:
the two checks ended with the status 0. Before the image, the same trial failed with `exec: mise: not found`.

| Measure | Number |
|---|---|
| Create from the image, until the first command | 1.75 s |
| The plan, cold | 0.96 s |
| The plan, warm | 0.22 s |
| Used memory in the guest before the plan, with two PostgreSQL servers | 186 MB |
| Sleep | 3.3 s |
| Wake | 1.8 s |
| The complete trial | 14.3 s |

At the end, `smolvm machine ls` had no machine, `work_environments` had no line, and Koba found no machine
without a line. The image stays on the disk.

## Not measured in part 3

- `mise run verify` and `checks:test` in a machine. They needed `docker compose` for the task `db:start`
  then, and the guest has no Docker. Part 4 has the later runs.
- A step 9 of a real ticket in a machine. The tests use a false program in place of smolvm.
- How many machines work at the same time, and how many sleep.
- The wait for free memory or disk, and the sleep by itself, with a real machine. The tests use given
  numbers and a false program.
- A Linux server, and another Mac.

# Part 4: the check commands of step 9 in the machine of a ticket

Date: 2026-12-30, the same Mac, smolvm 1.45.0. `Koba.Sandbox.TicketMachine.checks/4` ran each step with
the real program, as the runner calls it for step 9. The database of Koba was a test database. No real
ticket and no real Koba had a part in it. The revision was `217f87b` with the change of this part, as a
commit in a copy of the repository. A second commit there changed one line of `lib/koba/server_mode.ex`.
The image was the one of part 3, `nakamadevs-koba-b92be5e52e6fdb14`. Koba built nothing.

## What changed for the guest

- The task `db:start` runs `scripts/db_start.pl`. It starts nothing when PostgreSQL answers on the ports of
  `compose.yaml`. On the host, the containers of Compose answer, and the task takes 0.02 s. In the guest, the
  servers of the image answer, and the task needs no Docker.
- The `psql` of the host does not start: a library of it is missing. So the script does not use `psql`. It
  sends the first message of the protocol of PostgreSQL with the user, and reads the first byte of the answer.
- `scripts/test_run.pl` removes the databases of a run with the `psql` of the computer when Docker is absent.
- `scripts/related.pl` runs `mix deps.get` first when a copy has no folder `deps`. A new machine has none.
- `Koba.Sandbox.Machines.put/3` gives the guest the commit where the revision left `origin/main`, under this
  name. Without it, `scripts/related.pl` stopped with "Koba cannot find the base commit".
- A machine from an image gets the default list of 12 hosts of `Koba.Sandbox.Hosts`. All 12 had an address,
  and smolvm made the machine.

## `mise run verify:related`, the program of step 9 of this repository

The machine had 4 processors and 4096 MiB. The host has 10 cores, and other work used it at the same time:
its load average was 15 to 26. On the host, the same command ran in a new clone of the same commit. Both
sides started without packages and without build files.

| Measure | In the machine | On the host |
|---|---|---|
| Status | 0 | 0 |
| `mise run verify:related`, cold: the packages, the stories, the secret scan of 305 commits, the format, the compile, and 1 test file with 5 tests | 185 s | 180.8 s |
| The same command a second time | 11.9 s | 8.3 s |
| The complete step of Koba: machine from the image, revision, services, the command, and sleep | 202.4 s | |
| Used memory in the guest after the command | 295 MB, and 1050 MB of file cache | |
| Memory of the machine process on the host, awake | 1003 MB | |
| Used disk in the guest | 1.7 GB, of this 129 MB of packages and 206 MB of build files | |
| Folder of the machine on the host, asleep after the first command | 1.79 GB | |
| Folder of the machine on the host, awake after the second command | 3.9 GB | |

In the guest, the script found the base `2688e28`, one changed file, and the related test
`test/koba/server_mode_test.exs`. The task `db:start` said "PostgreSQL answers already on the port 54391 and
54392, so nothing starts." The guest has no program `docker`.

## All checks of the repository, in the same machine

Koba ran `checks:setup`, `checks:secrets`, `checks:static`, `checks:assets`, `checks:test` and `checks:specs`
as the check commands of one step.

- `checks:setup` passed: `mix deps.get`, and `mix assets.setup` downloaded esbuild from `registry.npmjs.org`
  and Tailwind from a release of GitHub.
- `checks:static` and `checks:assets` passed. Each one left its record of a green check for the tree.
- No host was missing from the default list in these runs. No command failed because of a name without an
  address or a refused connection.
- `checks:test` did not pass. Two of the three parts ended. After 35 minutes, the third part gave no new
  result for 6 minutes, and the run was stopped by hand. Until then, 1859 tests had a result, and 132 of
  them failed. So `checks:specs` did not run, and this run has no status and no time for `checks:test`.
- The used disk in the guest was 2.0 GB then, and the used memory 685 MB.

The failed tests, by file: `runner_test.exs` 60 (with and without durable steps), `flow/engine_test.exs` 18,
`watch_test.exs` 6, `local_test.exs` 6, `connector/state_test.exs` 6, `evidence_proof_test.exs` 5,
`server_files_test.exs` 5, `outage_test.exs` 4, `image_workflow_test.exs` 4, `flow/queue_engine_test.exs` 4,
`command_watch_test.exs` 4, and 10 in 8 other files.

Four of these files ran again alone in the guest, to read the messages. The causes that this showed:

- The user of the guest is `root`. A test that makes a file or a folder that nobody can read fails,
  because `root` reads it. The tests of `local_test.exs` could not remove their folders.
- The Git of Ubuntu 24.04 is 2.43. Three tests of `connector/state_test.exs` need
  `git init --ref-format=reftable`, which is newer.
- The watch of a command, `priv/work/claude.pl`, reads the processor time of `ps -axo pid=,ppid=,time=`.
  On Linux this text has whole seconds only. The tests of `command_watch_test.exs` and `watch_test.exs` then
  get "One command does nothing for 2 seconds." This is the code of Koba, and not the image.

The causes of the other files were not read.

At the end, `smolvm machine ls` had no machine, `work_environments` had no line, and Koba found no machine
without a line. The image stays on the disk.

## Not measured in part 4

- The status and the time of the complete `checks:test` in a machine, and `mise run verify` there.
- A step 9 of a real ticket of the real Koba. A test of the runner uses a false program in place of smolvm.
- The same number of processors on the two sides, and a host without other work.
- A repository with a list of hosts in `koba.json`, with a real machine.

# Part 5: the complete tests in the machine of a ticket

Date: 2026-12-30, the same Mac, smolvm 1.45.0. `Koba.Sandbox.TicketMachine.checks/4` ran each step with
the real program, as in part 4. The database of Koba was a test database. No real ticket and no real Koba
had a part in it. The revision was `1945657` with the change of this part, as a commit in a copy of the
repository.

## The causes, and where each one is corrected

Part 4 named three causes. Two were right. The third was wrong: the whole seconds of `ps` on Linux do not
fail a test. The watch of a command asks `lsof` for the ports of a command, and the guest had no `lsof`.
With `lsof`, the tests of `command_watch_test.exs` and `watch_test.exs` pass with the code of
`priv/work/claude.pl` as it was. So this file did not change.

| Cause | Tests that failed | Correction |
|---|---|---|
| The check before a start of a step looked for `claude` in the search path of Koba, and not in the one of the step. The guest has no real `claude` | 78 and more: `runner_test.exs`, `flow/engine_test.exs`, `flow/queue_engine_test.exs`, `outage_test.exs`, `command_watch_test.exs` | Product code: `Koba.Work.Profiles` |
| The user of the guest was `root` | Tests with a file that nobody can read | Image: a user `koba`, and `koba-user` runs each check as this user |
| Git 2.43 of Ubuntu 24.04 has no `--ref-format=reftable` | 3 of `connector/state_test.exs` | Image: Git 2.56.1 from the package source of the Git maintainers of Ubuntu |
| No `lsof` in the guest | `command_watch_test.exs`, `watch_test.exs` | Image: the package `lsof` |
| No `jq` in the guest. `scripts/server/image.sh` needs it | 4 of `image_workflow_test.exs` | Image: the package `jq` |
| The `pgrep -f` of Linux also finds the program that starts it. The one of macOS does not | 6 of `flow/engine_test.exs` | Test: `pgrep` starts directly |
| The folder of a test went away before the keeper of the release had ended. The release then wrote one more line | 10 of `local_test.exs` | Test: the end of the keeper comes first |
| `git worktree repair` works in the order of the file system, which is not the same on Linux | 1 of `connector/state_test.exs` | Test: the folder says which branch it has |
| A reader of a session that finds an error ends after its answer. In the guest, this was before the join of the test | 1 of `session_live_test.exs` | Test: the end of the reader also ends the wait |
| `docker compose config`. The guest has no Docker | 5 of `server_files_test.exs` | Tag `docker`: a computer without `docker` does not run them |
| `/usr/bin/sandbox-exec`, which only macOS has | 1 of `sandbox_qemu_test.exs` | Tag `macos`: another system does not run it |

The numbers of failed tests come from runs of these files in the guest, and not from one complete run.

## The image

- Inputs: as in part 3, and the build script 3. Key: `15ffc1daa77e6698`.
- New in the guest: the user `koba` (number 1001) with the tools of mise in its folder, `koba-user`, Git
  2.56.1, `lsof`, `jq` and `procps`.
- File: `~/.koba/images/nakamadevs-koba-15ffc1daa77e6698.smolmachine`, 437965553 bytes (418 MiB). The two
  older images of this repository are removed.

| Measure | Number |
|---|---|
| Build of the image: machine, setup, pack, removal of the machine | 113 s |
| Folder of the machine of the build on the host | 1.46 GB |

## All checks of the repository, in the machine of the ticket

The machine had 4 processors and 4096 MiB. The host has 10 cores, and other work used it at the same time:
its load average was 15 to 26. The first column is a new machine without packages and without build files,
with a revision that still had two of the test faults of the table. The second column is the same machine
after its sleep, with the last revision. The times of the host are the 6 last complete runs of
`scripts/test_run.pl 3` in the checkout, from `tmp/test-history.jsonl`, with the same other work.

| Check | New machine | Same machine, next step | On the host |
|---|---|---|---|
| `checks:setup` | 116 s, status 0 | 3 s, status 0 | |
| `checks:secrets` | 1 s, status 0 | 2 s, status 0 | |
| `checks:static`, with the compile | 101 s, status 0 | 2 s, status 0 | |
| `checks:assets` | 2 s, status 0 | 1 s, status 0 | |
| `checks:test` | 465 s, status 2: 2 failed tests | 465 s, status 0 | 1001 s to 1128 s |
| `checks:specs` | status 1 | status 1 | |
| The complete step of Koba | 824 s, with the build of the image | 483 s | |

- The last run of `checks:test` had 2252 tests: 2246 passed, 0 failed, and 6 were excluded. The three parts
  took 346 s, 260 s and 463 s.
- The 6 excluded tests are the 5 of `server_files_test.exs` with the tag `docker` (K37-AC1, two of K37-AC6,
  K37-AC7, K37-AC18) and the one of `sandbox_qemu_test.exs` with the tag `macos`, "the CLI runs a synthetic
  adapter fixture without a guest".
- `checks:specs` does not pass in the guest. K37-AC1, K37-AC6 and K37-AC7 have no proof there, because
  their tests are excluded. K37-AC18 has another test that passed. The script also names K97-AC4, which has
  no test with its identifier in the repository.
- The used disk in the guest was 2.0 GB, of this 317 MB of build files and 126 MB of packages. The used
  memory after the run was 322 MB.
- The folder of the machine on the host, asleep after the last run, was 5.8 GB with the saved memory.

At the end, `smolvm machine ls` had no machine, `work_environments` had no line, and Koba found no machine
without a line. The newest image stays on the disk.

## Not measured in part 5

- `mise run verify` as one command in a machine.
- A complete run of the tests on the host for the same revision, at the same time, and a host without other
  work. The times of the host are older runs of other revisions.
- The same number of processors on the two sides.
- A step 9 of a real ticket of the real Koba.
- smolvm keeps an extracted copy of each image in its cache. The copies of the two removed images are
  still there.
