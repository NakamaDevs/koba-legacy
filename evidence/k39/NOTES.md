# K39: notes

2026-12-28. Spec: [K39](../../docs/specs/k39-correct-ticket-states.md). All data is invented.

## The tests

The tests for K39-AC1 to K39-AC4 and K39-AC7 ran first against the old code and failed: 6 of 35 for the state and the
step, and 4 of 13 for the closed tickets. The tests for K39-AC5, K39-AC6, K39-AC8, and K39-AC9 did not have a separate
run against the old code.

## K39-AC10: the pages in a real browser

A headless Chromium opened Home, Tickets, and the pages of two tickets. Koba ran in the test environment, with an own
database, port 4279, an own home folder, and false programs for `claude`, `rex`, `gh`, and `open`. No page started one
of them. Nobody pressed a button that starts or publishes something.

| Check | 1280 pixels | 375 pixels |
|---|---|---|
| Home: the warning, the line "3 open tickets have no repository", and "Waiting for you (4)" | Readable | Readable |
| "Waiting for you": EX-12 (you, urgent, two repositories), EX-13 (you, medium), EX-14 (no assignee), EX-15 (another account) | In this order | In this order |
| Tickets: "building", "verifying", "unknown", and the signs of each pull request | Readable | The table scrolls in its card, as before |
| Tickets: the card "Tickets with no repository (3)" and its text for `koba.json` | Readable | The text scrolls in its box |
| The page of EX-21: step 10, with the reason "(failed check) is ready for review" | Readable | Readable |
| The page of EX-9, a closed ticket: the warning | Readable | Readable |
| `scrollWidth` and `clientWidth` of each page | 1280 and 1280 | 375 and 375 |
| Errors in the console | None | None |

Pictures: [Home](home-1280.png), [Tickets](tickets-1280.png), [a ticket](ticket-1280.png),
[a closed ticket](closed-1280.png), and the same with 375 pixels: [Home](home-375.png), [Tickets](tickets-375.png),
[a ticket](ticket-375.png), [a closed ticket](closed-375.png).

In the first try, some pages did not connect. The cause was the test server: it used the database pool of the tests, which
gives one connection to one process. With the normal pool, 32 of 32 page loads connected, each in less than 0.6 s.

## Two defects from before

The gate found 21 failures. One was in a new test of K39. The other 20 were also there without the change of K39:

- `Koba.Command.run/2` looked for a program only in the `PATH` of Koba, and not in the `PATH` that the program gets. The
  tests of the planner and of the setup then started the real `claude`, which had no login in the folder of the test.
- One test for K12-AC5 needed a global Elixir in `mise`. Its repository now names its tools.
