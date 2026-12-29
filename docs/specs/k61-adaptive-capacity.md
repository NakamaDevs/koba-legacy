# K61. Adapt new starts to the computer

Issue [#136](https://github.com/NakamaDevs/koba/issues/136). Target release `v0.32.0`.
This changes decisions 11 and 12 of [K46](k46-stay-up-on-a-busy-computer.md).

## Goal

Protect the interactive computer while useful work continues. Show why Koba starts or waits.
Do not ask the owner to tune a load number every day.

## Decisions

- A blank maximum lets Koba use the computer profile. The safety ceiling is 20 steps.
  Keep saved limits, including 2, since an old setting can be an explicit choice.
  A blank load limit uses a profile of this computer. Keep the combined CPU and load guard.
  Use six per logical processor until three usable samples arrive. Keep at most 12 samples in memory.
  A usable sample has CPU use below 80%, a known load and no warning or critical resource pressure.
  Use the median load plus one per logical processor. Round up. Keep the limit between one and six per processor.
  Discard readings after one minute. Never use busy readings to raise the limit. An explicit limit always wins.
- Share one recent local sample. Measure away from a page, the queue lock and the work server.
  Stop sampling after one minute without demand. Never run a measurement on a read-only server.
  An unavailable or old CPU reading permits at most one local step. Do not infer zero load.
  Sample every five seconds after the last reading. Expire the sample after 15 seconds.
  Stop a measurement after ten seconds. Show the time of the probe, including the one-second CPU reading.
  A probe that takes three seconds or more limits concurrency to one. This measures the response of the probes.
  It gives no measure of the response time of a page or a remote server.
- An agent does not reserve a processor. It is not a heavy step. See decision 5 of [K54](k54-queue-of-tickets.md).
- Reserve approximately two idle logical processors per heavy step, within the configured maximum.
  A single high reading can reduce concurrency to one. Two readings at or above 95% stop new starts.
  Three consecutive CPU readings at or above 80% also stop new starts, even with a low load average.
  Count independent readings only. A missing or expired sample breaks the sequence.
  After saturation, require two readings below 90% before reopening. Critical memory pressure stops new starts.
  Elevated pressure limits concurrency to one. Missing memory telemetry stays unknown.
  Read available memory on Linux and memory pressure on macOS. Read the disk of the workspace.
  Less than 5% free memory or less than 2 GiB free disk space stops new starts.
  Less than 15% free memory or less than 8 GiB free disk space limits concurrency to one.
  A missing reading is unknown. Do not guess the free space. Show the reason for each limit.
  These are initial rules. Review them with actual queue delay and user response time.
- Count running and queued work per computer. Keep running steps when a target falls.
  The queue retains its order and the transaction rechecks the current count under the existing lock.
  Count each ticket that can restart against the places on its computer for this check.
  A held ticket cannot use the place that another ticket in the same check already needs.
  Do not use local load to delay a remote step. A remote server uses its configured ceiling.
  Without an explicit limit, use one step on a server with no measurements.
  Show each server with heavy work or a waiting step. Count its places and show that its profile is unknown.
- When a reading limits this computer to one ticket, name the cause in the queue: no recent CPU reading,
  low disk space, low memory or a slow response. An explicit limit of one stays the reason.
  For a server, show its name and its limit. Do not describe it as this computer.
- Use the same decision on Agents and in its API. Put overrides behind an optional disclosure.
  Display age, CPU, memory pressure and current capacity. Show when observations are absent.
  Keep the layout useful on a phone. Show queue and runs on `/agents`.
  Keep the queue cost with the queue. Put the daily limit in execution settings.
  Put execution options on `/agents?view=settings`. Only this page reads the list of Rex servers.
  Keep the old settings. Allow a blank maximum in the database for automatic capacity.
  On rollback, replace only blank maximum values with 2 and restore the old default.

## Criteria

```gherkin
Scenario: K61-AC1 Local capacity
  Then high load alone lets an idle CPU work
  And pressure reduces the number of starts without stopping current work
  And remote work ignores local load

Scenario: K61-AC2 Recovery
  Then one CPU spike cannot cause a long wait
  And sustained saturation holds new starts until two better samples
  And missing or expired readings cannot use the full budget

Scenario: K61-AC3 Shared observations
  When two clients request capacity during one measurement
  Then each gets the cached value without waiting for the measurement
  And a failed measurement cannot stop its supervisor

Scenario: K61-AC4 Explain the decision
  Then the page and read API show the same local decision and configured ceiling
  And the queue gives an actionable reason and resumes after pressure drops
  And the page hides optional limits until needed
  And a limit of one ticket names the reading that caused it

Scenario: K61-AC5 Automatic capacity
  Given a new setting without a maximum
  Then the local profile sets the limit and a remote server without a profile gets one place
  And a saved maximum can reduce the limit
  And the owner can clear the override
  And the page and API show each remote queue without local measurements

Scenario: K61-AC6 Resource pressure
  Then low disk space and memory pressure reduce starts independently
  And expired observations cannot keep a queue closed

Scenario: K61-AC7 Execution settings
  Then the queue shows the current capacity and runs without settings forms
  And the execution page shows the settings without queue or run controls

Scenario: K61-AC8 Recent local load
  Given three calm readings on the same computer
  Then Koba uses their median to set the automatic load limit
  And a busy computer cannot train the limit higher
  And a slow measurement reduces starts
  And an explicit override wins and the profile expires

Scenario: K61-AC9 Sustained CPU pressure and a waiting batch
  Given three consecutive busy samples with low load
  Then Koba holds new local work until it sees recovery
  And one free place can wake only one ticket on this computer
  And another computer has its own places
```

## Proof

Use controlled samples, a real local sampler, a waiting step and separate node identities.
Check phone and desktop in both themes. Never infer remote resources from a local reading.

## Plan

- Test automatic limits and pressure in `Capacity` and `Heavy`. Read the profile in `Sampler`.
- Test queue recovery in `HeavyTest`. Use the same decision at admission and on both pages.
- Test sustained pressure in `CapacityTest` and one batch in `QueueTest`.
  Measure three real samples with `evidence/gh136/measure.exs`. Do not start an agent.
- Test the settings and the read API in `AgentsLiveTest` and `ApiPlacesTest`.
  Check the page in a browser. Record results in `evidence/gh136/`.
