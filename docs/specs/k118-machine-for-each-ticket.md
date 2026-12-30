# K118: A virtual machine for an environment

Issues: [#118](https://github.com/NakamaDevs/koba/issues/118) and
[#226](https://github.com/NakamaDevs/koba/issues/226). State: the two engines, the records and the pages are
done. The open parts are in "Limits".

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
   Without the setting, the guest reaches all hosts. With an empty list, it has no network. The list is fixed
   when Koba makes the machine. Tart has no list.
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

## Limits

- Tart suspends only a macOS guest. So its sleep stops the Linux guest: its memory and its processor time are
  free, and its disk stays. A wake starts it again from the disk. The programs of the guest do not go on.
  smolvm does not have this limit.
- The network of a Tart guest has no list of permitted hosts. The list of smolvm is one for all machines, and
  it has no default: without the setting, the guest reaches all hosts.
- A machine of smolvm that sleeps keeps its saved memory on the disk. The time and the space of a sleep grow
  with the used memory. This was measured only with a small guest.
- A new machine of smolvm is a copy of the prepared image, 128 MB with the default image, and not a
  copy-on-write clone. smolvm can branch a machine that runs, and Koba does not use it yet.
- Koba makes no macOS guest yet. This is the reason for the second engine, and it is open.
- smolvm was installed and measured on one Mac only, in the release 1.45.0. Koba does not install it.
- No image for a repository is prepared. The default images have no mise and no PostgreSQL, so a test plan
  with mise fails there.
- A step of a ticket does not run in a machine yet, and Rex shows no tab of a machine.
- No machine sleeps by itself, and the end of a ticket removes no machine by itself.
- Koba does not look at the free memory or disk before it makes a machine.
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

## Evidence

`evidence/gh118/NOTES.md` has the measured numbers of the real runs of the two engines, and a table that
compares them. The tests use a false program in place of `tart` and of `smolvm`, so no test starts a machine.
