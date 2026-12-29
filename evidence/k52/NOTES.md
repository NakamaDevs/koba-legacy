# K52: notes

2026-12-28. Spec: [K52](../../docs/specs/k52-read-everything-through-mcp.md). All data is invented.

## The tests

The tests and the code were written together. No run of the tests against the old code is recorded.

The last run of all related files had 374 tests and 1 failure. The failure was in the data of the new test for K52-AC14.
After the correction, the files `api_places_test.exs`, `pages_rule_test.exs`, and `tasks_live_test.exs` had 26 tests and
0 failures.

## The pages in a real browser

A headless Chromium, with an own server on port 4309 and an own database. No reader started. The pages were Home,
Tickets, Tasks, one task, one ticket, Steps, Repositories, Agents, Models, and Notifications.

| Check | 1280 pixels | 375 pixels |
|---|---|---|
| The page connects, and no ID is there two times | Yes | Yes |
| `scrollWidth` is `clientWidth` | Yes | Yes |
| Errors in the console | None | None |

Before the correction, Tasks had a width of 813 pixels on a screen of 375, and one task had 533. Their tables now scroll
in their cards.

Not checked in a browser: Map, Plan, repository tasks, Computers, Sessions, and sign-ins.

## The real command

`koba page`, `koba page NAME`, and `koba errors` read this server. The first try showed that the times of a finding did
not say UTC. This is corrected.
