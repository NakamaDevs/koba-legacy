# Why people open Koba

[Journey](journeys.md) · [Acceptance examples](examples.md) · [Data behind each claim](data-flow.md)

These are proposed stories. An ID links the reason for the work to concrete examples.
The default journey needs no reader. The owner can inspect or redirect work at any time.

```story
Story: J01 See what changed
  When I return after two days,
  I want to see verified changes and the most urgent remaining work,
  so I can tell what works and whether priorities need to change.
  Checks: K119-AC1, K119-AC2, K119-AC28
```

```story
Story: J02 Continue in the right repository
  When I find the same repository in two workspaces,
  I want Koba to recover the intended copy and its policy,
  so I can rely on the work without configuring another checkout.
  Checks: K119-AC3, K119-AC4
```

```story
Story: J03 Define the right change
  When an issue only says to repair the import,
  I want Koba to infer a reproducible check and its scope from prior work,
  so I can verify the intended change afterward.
  Checks: K119-AC5, K119-AC6
```

```story
Story: J04 Work without a visit
  When I am away for two days,
  I want Koba to find and complete eligible work under existing rules,
  so I can return to working changes without starting or renewing a plan.
  Checks: K119-AC7, K119-AC8, K119-AC29
```

```story
Story: J05 Recover without wasting work
  When an independent phone check fails,
  I want Koba to keep the valid desktop result and isolate the fault,
  so I can get useful proof without repeating every step.
  Checks: K119-AC9, K119-AC10, K119-AC30, K119-AC31
```

```story
Story: J06 Continue the same thread
  When Koba or a node restarts,
  I want to follow the original attempt from another device,
  so I can see the result without starting a second worker.
  Checks: K119-AC11, K119-AC12
```

```story
Story: J07 Avoid unnecessary interruptions
  When an agent cannot apply its first approach,
  I want it to investigate the cause and pursue viable alternatives,
  so I can leave recovery to Koba unless only I can resolve the remaining question.
  Checks: K119-AC13, K119-AC14, K119-AC32
```

```story
Story: J08 Trust a quiet morning
  When I check the phone after a long absence,
  I want to know which sources reported recently,
  so I can tell a quiet night from a lost connection.
  Checks: K119-AC15, K119-AC16
```

```story
Story: J09 Inspect evidence in context
  When a check changes from failed to passed,
  I want to compare the two attempts and play the result,
  so I can judge whether the fix actually works.
  Checks: K119-AC17, K119-AC18, K119-AC33
```

```story
Story: J10 Know what shipped
  When a change has several delivery destinations,
  I want to see what each destination received and verified,
  so I can report what people can actually use.
  Checks: K119-AC19, K119-AC20
```

```story
Story: J11 Keep useful work moving
  When one account reaches its limit or the tracker goes offline,
  I want independent local work to continue within its limits,
  so I can avoid a global stall and duplicate updates.
  Checks: K119-AC21, K119-AC22
```

```story
Story: J12 Try alternatives and recover space
  When I compare two fixes in disposable environments,
  I want Koba to check each candidate and reclaim space after it preserves the results,
  so I can trust the chosen fix and inspect the alternatives.
  Checks: K119-AC23, K119-AC24, K119-AC34
```

```story
Story: US-13 Detect regressions
  As a service owner,
  I want Koba to detect and repair sustained regressions,
  so that I can verify the improvement against a comparable baseline.
  Checks: K119-AC25
```

```story
Story: US-14 Route new work
  As a maintainer of two workspaces,
  I want Koba to route work using its source and scope,
  so that I can rely on the separation between projects.
  Checks: K119-AC26
```

```story
Story: US-15 Use Koba to improve Koba
  As a maintainer,
  I want to update the coordinator during a local acceptance run,
  so that I can ship improvements without losing work.
  Checks: K119-AC27
```
