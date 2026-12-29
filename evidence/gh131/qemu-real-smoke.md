# Two synthetic QEMU guests through Rex

On 2026-12-29, two local QEMU 8.2.1 trials completed through Koba's QEMU
command. They used a separate foreground Rex test server and two Rex blocks.
The server listened only on a new private Unix socket. It did not restore or
save sessions. It did not use the owner's Rex server.

The guests were built from `test/support/qemu_guest/`. They are freestanding
ARM64 code. They use the ARM64 Linux image header for QEMU's boot protocol.
**They are not Linux guests.** They read the QEMU-generated device tree, sum
1 through 100 and report the result on serial. They do not access the disk or
network. Both candidates execute the same arithmetic. This is not a solution comparison.
The supplied initrd is a synthetic placeholder that the guest ignores.

Both commands exited with status 0. The control and candidate each reported
5050. Koba checked the per-trial token and reported the temporary disk removed.
The resource identifiers were different. A direct file check confirmed that
both directories were absent. The synthetic base disk had this SHA-256 before
and after the checks:

`30e14955ebf1352266dc2ff8067e68104607e750abb9d3b36582b8af909fcb58`

| Trial | Result | Temporary resource |
| --- | --- | --- |
| `test-control-final` | Guest reported 5050; command exited 0 | `koba-vm-9bbf64db6c9e2346ee0323c3abe4bab5`, removed |
| `test-candidate-final` | Guest reported 5050; command exited 0 | `koba-vm-a284d7da2bfc6cae225bc999edb69dc4`, removed |

Each run used TCG, one virtual CPU, 128 MiB guest memory, `-nic none`,
`-nodefaults` and a separate qcow2 overlay. The macOS sandbox profile denied
network and host writes outside the trial directory. No network probe was run.
The guest did not write to its overlay. This does not prove overlay isolation,
Linux support, host CPU or memory limits, or isolation from all host reads.

The installed QEMU bundle had missing relative library links. Copies of its
executables and links to its existing libraries were placed in a temporary
folder. Nothing was installed or changed in the bundle. Their SHA-256 values:

- `qemu-system-aarch64`: `e2c7da1136f634e52b7df73fee3f1f1b27fb596f2ce08b8ad6d992f7bdf8e185`
- `qemu-img`: `885cd69771810d75109d5f0fdbae7be30b816637324138606af3ded650a46e5c`
- Synthetic kernel: `77bf0b382083fd1bc100c5cce8190f233e2ad85659d608be24a3e5f452e10f22`

The executable hashes do not attest their shared libraries. No owner VM or
existing guest image was used. The test-only Rex server was stopped afterward.

The first Koba attempt failed to create the overlay. The operating system
resolved `/var` to `/private/var` when it checked the sandbox path. Koba now
creates its macOS trial directory under `/private/tmp`. The rerun passed.

Build the synthetic guest with existing `clang` and `ld.lld` tools:

```sh
mkdir -p tmp/qemu-smoke
clang -target aarch64-none-elf -ffreestanding -fno-stack-protector -O2 -c test/support/qemu_guest/boot.S -o tmp/qemu-smoke/boot.o
clang -target aarch64-none-elf -ffreestanding -fno-stack-protector -O2 -c test/support/qemu_guest/guest.c -o tmp/qemu-smoke/guest.o
ld.lld -T test/support/qemu_guest/link.ld --oformat=binary tmp/qemu-smoke/boot.o tmp/qemu-smoke/guest.o -o tmp/qemu-smoke/kernel.bin
truncate -s 1048576 tmp/qemu-smoke/base.raw
printf synthetic-initrd > tmp/qemu-smoke/initrd
```

Use the pinned local QEMU installation and configuration shape in
[qemu-adapter.md](qemu-adapter.md). Do not copy the example configuration
without first approving its executable and guest assets. Use a separate test
Rex server and session. Run the documented command once per trial. These
commands require a local Unix socket; the sandbox rejected that socket here.
The approved test used scoped access for the isolated server and its blocks.

Automated restart is not implemented. A caller must reserve a trial durably
before launch. A lost result cannot authorize a duplicate launch. The CLI
shows a guest report, not a verified release or a comparison winner.

The test-only server instance was `7c5f92c6-38e9-4345-91d0-75ef8485ad6f`.
The session was `session:01a2c16c-d8c3-799d-b3d6-82e960e85438`. The two
result blocks were `block:01a2c16e-fb35-7410-b8ee-c6e07b4e2208` and
`block:01a2c16f-1268-7f99-a851-fc3a2de8b11a`. All were on the test socket.
The server and its test runtime were removed after both commands exited.
A separate process-list check was unavailable in the sandbox. Each QEMU
command had already exited with status 0 before its block reported success.

An initial detached test-server start failed during launchd bootstrap. A
read-only check found no service with that test-only label. The successful run
used `rex server run` in the foreground, with an explicit Unix socket.
