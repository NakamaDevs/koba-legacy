# K52: notes

2026-12-28. Spec: [K52](../../docs/specs/k52-read-everything-through-mcp.md). All data is invented.

## The tests

The tests and the code were written together. No run of the tests against the old code is recorded.

The last run of all related files, after the merge of K49 and K51, had 374 tests and 0 failures.

Each of these changes made the tests fail, and each one was then removed:

| Change in the code | Tests that failed |
|---|---|
| The page Models has no entry in `Koba.Api.Pages` | K52-AC1, two tests |
| The limit of an answer is 60,000 bytes | K52-AC4 and K52-AC7 |
| `Answer.clean` keeps the paths of the computer | K52-AC6 |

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
