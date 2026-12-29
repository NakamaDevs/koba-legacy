# Jido comparison of two synthetic guests

On 2026-12-29, Koba ran two local QEMU 8.2.1 guests through Jido. The
experiment used a foreground Rex test server on a private Unix socket. The
server had no TCP listener, restored no sessions and used an empty environment.
It did not use the owner's Rex server, sessions, VM or guest images.

Both guests came from `test/support/qemu_guest/`. They are bare-metal ARM64
fixtures, not Linux. The candidate was compiled with `KOBA_WRONG=1`, which adds
one to the sum. They used the same synthetic raw disk, initrd, seed, guest
memory, virtual CPU and QEMU executable. Each used a separate qcow2 overlay.
QEMU had `-nic none`, `-nodefaults` and a macOS sandbox profile that denied
network and host writes outside the trial directory. No guest network probe
was run. Neither guest wrote to its disk.

| Trial | Guest result | Expected | Koba result | Cleanup |
| --- | ---: | ---: | --- | --- |
| `control` | 5050 | 5050 | passed | confirmed |
| `candidate` | 5051 | 5050 | failed | confirmed |

The results are guest reports, not independent guest attestation. The two guest
kernel digests were different. The synthetic base disk had the same digest
before and after the run. Host memory and overlay storage were not limited.
No real software release or comparison winner is established.

Jido saved one claim and one result for each scoped trial. After both temporary
resources were removed, Koba restarted Jido and requested both trials again.
It returned the saved results and retained two events per trial. A fresh second
process then read both results from the isolated test database. It did not
launch QEMU. A focused concurrent test also confirms that an unfinished claim
returns unknown instead of starting a second trial.

The two temporary directory IDs were distinct:

- `koba-vm-1816fea41dacd6222b1f542e0555e401`
- `koba-vm-a754ef2e6ae7a53875e077c3f09878fe`

A direct check found both absent. The synthetic guest digests were:

- Control: `b96fb1cd3df4335e937c0048b0a851bc076d676e37e4d17c77603705ec2b3629`
- Candidate: `284c686bd5a57715263411c9d519d93d2d194a40fe83449f8110faf5bfb33846`
- Base disk: `30e14955ebf1352266dc2ff8067e68104607e750abb9d3b36582b8af909fcb58`

The test-only Rex session was `session:01a2c176-3f79-73f3-9c23-244bef232531`.
The comparison block was `block:01a2c176-fb72-7c93-90d5-c201f3f8ce6f`.
The fresh-read block was `block:01a2c177-84bb-7d58-a681-d15cc946a36b`.
The test server was stopped after the checks. No external service was contacted
by either guest. The Jido records remain in the isolated test database.

For a repeat, build the fixtures as in [qemu-real-smoke.md](qemu-real-smoke.md),
and compile `guest.c` once more with `-DKOBA_WRONG=1` into `bad.bin`. Give the
resulting good binary the name `good.bin`. Use the same synthetic `initrd` and
`base.raw`. Supply a separately approved local QEMU installation.

Set `MIX_ENV=test`, a dedicated `KOBA_TEST_DATABASE` whose name starts with
`koba_test_`, `KOBA_SMOKE_ROOT` to that fixture directory, `KOBA_QEMU_ROOT` to
the temporary QEMU runtime, and `KOBA_SMOKE_EXPERIMENT` to a new test ID. In a
separate test-only Rex session, run:

```sh
mix run --no-start --no-deps-check --no-compile test/support/qemu_guest/jido_smoke.exs
mix run --no-start --no-deps-check --no-compile test/support/qemu_guest/jido_read.exs
```

These commands start only the test repository and Jido. They do not start
Koba's pollers. An unknown claim is not retried. The focused regression command
is:

```sh
ERL_FLAGS='+S 2:2 +SDcpu 1 +SDio 1' KOBA_SESSION_PREFIX=test- KOBA_TEST_DATABASE=koba_test_gh125_agent mise exec -- mix test test/koba/sandbox_trials_test.exs test/koba/sandbox_qemu_test.exs
```

A replay used the same saved records after both temporary QEMU executables lost execute permission. The replay returned the same resource IDs and two events per trial. No guest could start during that replay.
