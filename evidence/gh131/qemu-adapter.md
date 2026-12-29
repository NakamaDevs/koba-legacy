# QEMU adapter evidence

This is the original adapter experiment. No VM or guest ran in this pass.
See [the later QEMU smoke check](qemu-real-smoke.md) for two synthetic guests.
The executable fixtures and their image files contain synthetic data only.

The installed Tart 2.32.1 help lists NAT, host-only and Softnet modes.
It does not list a mode with no network device. Tart clone can prune storage.
This experiment does not run Tart, inspect an owner's VMs or clone an image.

An existing QEMU bundle contains help text for `-nic none` and for
`qemu-img create -f ... -b ... -F ...`. Its executables did not start.
They reported missing dynamic-library links. No dependency was installed.
The help text and fixture tests do not prove a real QEMU boot.

The adapter accepts pinned local executables, kernel, initrd and raw disk.
It copies and hashes each asset. It gives each trial a private directory.
It creates a qcow2 overlay. It passes `-nic none` and `-nodefaults`.
A macOS sandbox profile denies network and writes outside the directory.
The profile also denies reads under `/Users`. Other host reads are not excluded.
The guest reports the fixture result over serial with a fresh token.
A guest report is not independent proof of guest isolation or product acceptance.

The caller owns the image and the executable trust decision. An automatic caller
must reserve each trial durably. The adapter does not deduplicate a restart.
It retains the directory if it cannot establish that the worker ended.
It waits for a live worker before cleanup after caller loss. A host crash can
still leave temporary files. A Koba process restart can also leave them.
Host memory and overlay storage are not limited.
Guest memory, one virtual CPU and command time are configured. They are not
measured host resource limits.

Injected runner results are labeled as synthetic fixtures. The synthetic tests
cover two trial directories, digest mismatch, CLI flags,
wrong guest output, timeout, caller loss, and confirmed directory removal.
The CLI test runs synthetic executable fixtures. It does not start a VM.
Run the focused test with the isolated test database and scheduler limits:

```sh
ERL_FLAGS='+S 2:2 +SDcpu 1 +SDio 1' KOBA_SESSION_PREFIX=test- KOBA_TEST_DATABASE=koba_test_gh125_agent mise exec -- mix test test/koba/sandbox_qemu_test.exs
```

A person can run an approved fixture in a designated synthetic Rex session.
The local JSON file contains only the approved executable paths, asset paths,
SHA-256 digests, `memory_mib` and `timeout_ms`. Run one command for each trial.
This command was not run against a Rex server in this experiment:

```sh
rex -S <server> run -s <synthetic-session> -c <worktree> --shell=none --wait -- mise exec -- mix koba.sandbox.qemu --config <local-json> --trial control-1 --candidate original --seed 100
```

For the second trial, use a new trial ID and `--candidate candidate`.
Do not start a replacement when the first result is unknown.

The local JSON file has this shape. Replace each placeholder with an approved
absolute path or its lowercase SHA-256 digest. The disk is a raw image. The
kernel and initrd must implement the synthetic serial protocol above.

```json
{
  "qemu": "/absolute/path/to/qemu-system-aarch64",
  "qemu_sha256": "<64 lowercase hex characters>",
  "qemu_img": "/absolute/path/to/qemu-img",
  "qemu_img_sha256": "<64 lowercase hex characters>",
  "kernel": {"path": "/absolute/path/to/kernel", "sha256": "<64 lowercase hex characters>"},
  "initrd": {"path": "/absolute/path/to/initrd", "sha256": "<64 lowercase hex characters>"},
  "disk": {"path": "/absolute/path/to/raw-disk", "sha256": "<64 lowercase hex characters>"},
  "memory_mib": 256,
  "timeout_ms": 60000
}
```

The QEMU binary digest does not attest its dynamic libraries. A person must
approve the entire local installation and guest before a real trial.
