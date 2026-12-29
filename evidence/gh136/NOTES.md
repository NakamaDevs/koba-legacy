# Issue 136. Adaptive heavy steps

Date 2026-12-29. The queue, tickets and settings use synthetic data.

The first six capacity tests failed before the implementation. The disk test also started a step too early.
The profile test failed before Koba kept recent load readings.

The local test database used port 54392 and a separate name. The focused checks used
`MIX_ENV=test mise exec -- mix test test/koba/capacity_test.exs test/koba_web/live/agents_live_test.exs:56 test/koba/api_places_test.exs:170 test/koba/heavy_test.exs:86 test/koba_web/live/agents_live_test.exs:111 --seed 0 --timeout 180000`.
All 13 tests passed before the addition of the remote rows. They include the queue pause and restart,
the disk pressure hold and release, the age limit, the settings form, and the read API.
The final run used all of `test/koba/heavy_test.exs` in place of the single disk test.
It omitted the queue controls test. All 17 tests passed, including the remote rows.

One macOS reading used `mix run --no-start --no-compile` and `Koba.Work.Sampler.measure/0`.
It gave 100% CPU use, a load of 199.69, 10 logical processors, normal memory and normal disk space.
The combined guard would hold local starts. This reading gives no information about any remote server.

The UI uses the local CPU reading, the one-minute load, free memory and free workspace disk space.
The time of a probe includes a one-second CPU measurement. It measures no page latency.
The load profile expires in one minute and has no database table.

These checks do not establish the cost of a real build or the effect of a long queue.
The browser check and full verification are part of the integration run.

## Queue checks and sustained CPU pressure

Two new checks reproduced the faults. Three busy readings with a low load left one place open.
One check returned four held tickets for two free places on two computers.
After the change, all 37 capacity, queue and heavy step tests passed with seed 862407.
The test run took 71.4 seconds. It printed an `erl_child_setup` error 32 during the run.
The test process exited with status zero. The tests used synthetic tickets and controlled readings.

```sh
MIX_ENV=test ERL_FLAGS='+S 2:2 +SDcpu 1 +SDio 1' mise exec -- mix test test/koba/capacity_test.exs test/koba/queue_test.exs test/koba/heavy_test.exs --max-cases 1 --seed 862407
MIX_ENV=test ERL_FLAGS='+S 2:2 +SDcpu 1 +SDio 1' mise exec -- mix run --no-start --no-compile evidence/gh136/measure.exs
```

The second command read the local macOS computer with ten logical processors.
It used the current directory for the disk reading. It waited five seconds between probes.
The memory and disk readings were normal each time.

| Reading | CPU use | One-minute load | Probe time | Automatic places |
| --- | ---: | ---: | ---: | ---: |
| 1 | 70% | 15.09 | 1,029 ms | 1 |
| 2 | 83% | 15.97 | 1,022 ms | 1 |
| 3 | 75% | 20.74 | 1,023 ms | 1 |

The sample had only one reading above 80%. The new three-reading guard did not apply.
The calculation used no running tickets. The script started no agent or Koba server.
These readings give no estimate of how many builds this computer can sustain.
