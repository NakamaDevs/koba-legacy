# Issue 131. Local comparison

On 2026-12-29, six tests passed in the isolated checkout. The first test failed before the module existed.

```sh
MIX_ENV=test mise exec -- mix test test/koba/sandbox_test.exs --seed 0
MIX_ENV=test mise exec -- mix koba.sandbox --demo
```

The demonstration used a local BEAM process per trial. Each trial summed the integers from 1 to 1,000.
Both synthetic patches passed two checks. The order was control, second, second, control.

| Synthetic patch | Setup, µs | First run, µs | Warm run, µs | Warm range, µs |
|---|---:|---:|---:|---:|
| Control | 14 | 2 | 1.5 | 1–2 |
| Second | 16 | 7.5 | 7 | 7–7 |

The times are medians from two repeats. They do not establish a speed advantage for a real solution.
The tests preserved the result of a failed candidate and rejected a trial with different conditions.
The retention check kept unique work and an unconfirmed transfer. It authorized no deletion.

`Koba.Sandbox.report/2` summarizes a plan and its saved results. `run/3` reuses completed rows.
The caller must persist the rows to resume after a process restart. `retention/1` only gives a decision.
There was no disk transfer, guest, external command, remote host or real cleanup.
Disk and session names identify synthetic resources. They do not establish machine isolation.
Guest limits, sleep, wake, CPU, storage recovery, tokens and cost need a real provider and separate approval.
