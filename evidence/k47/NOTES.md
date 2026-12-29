# K47: notes

2026-12-28. Spec: [K47](../../docs/specs/k47-current-cycle-first.md). All data is invented.

## The tests

The tests were written before the code, but they had no separate run against the old code. The first run with the code had
127 tests and 5 failures. All were in tests from before: a fixture without the new date (3), the new order (1), and the
title of the list (1). After the corrections, the five files with a change had 37 tests and 0 failures.

## The queries

- GitHub: the full query of the tickets ran against this public repository. It gave 50 issues and no error.
- Linear: the query ran without a key. Linear checks the fields first: it accepted this query and asked for a sign-in, and
  it refused a query with a false field name. No real cycle of Linear was read.

## K47-AC8: the pages in a real browser

A headless Chromium, with an own server on port 4279 and an own database. No reader started.

| Check | 1280 pixels | 375 pixels |
|---|---|---|
| Home and Tickets: the filter, the order, the lines of the projects | Readable | Readable. The table scrolls in its card, as before |
| "All open" and "Date first" with Tab and Enter | The address and the rows change | The same |
| A new load of `/tickets?cycle=all&order=date` | The same rows | The same rows |
| `scrollWidth` and `clientWidth` of each page | 1280 and 1280 | 375 and 375 |
| Errors in the console | None | None |

Pictures: [Home](home-1280.png), [Tickets](tickets-1280.png), [all tickets, date first](tickets-all-1280.png), and the
same with 375 pixels: [Home](home-375.png), [Tickets](tickets-375.png), [all tickets](tickets-all-375.png).

## The second part

The new tests for K47-AC9 to K47-AC11 ran first against the old code: with the tests of #107, 8 of 47 failed. With the
code, 12 files had 90 tests and 0 failures.

In the browser, a false reader gave an error for two repositories, and there was no key for Linear. Home and Tickets show
both notices and the tickets with no repository, at 1280 and 375 pixels. Nothing is wider than the page, and the console
has no error. Pictures: [1280](notices-1280.png), [375](notices-375.png).
