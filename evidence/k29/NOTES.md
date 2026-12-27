# Evidence for K29, part 1: read Koba from an API and a command

Date: 2026-12-26. The code of this change, before its commit, on macOS. All data here is synthetic.

## The packages

`ash 3.42.1` is from 2026-12-15, and `ash_json_api 1.8.0` is from 2026-10-25. They bring 9 more packages. All 11
are at least 7 days old on hex.pm. No package that was there before has another version. They work with
`jido 3.0.0-beta.3`, `phoenix 1.8.19`, and `ecto 3.15.0`: the tests of K29-AC1 show it.

## The tests

- Before the code, 44 of the 46 tests in the new files and in `application_test` failed, because the modules
  did not exist. The two others look at the small domain and at the tests themselves.
- `mix precommit --partitions 4`, with its four parts at the same time, in four copies, and with a new database
  for each part: 727 tests, 0 failures (170, 202, 208, and 147). After that, only texts in `docs/` and
  `evidence/` changed.

## The corrections after the review

- A blank part of the address of a ticket gave 500, and `%207` gave ticket 7. Now Koba changes no part, and both
  give 404. A blank `?repository=` gave the tickets of all repositories. Now it gives 400. The new cases in the
  tests of K29-AC4 and K29-AC15 failed before the correction.
- The test of the command for K29-AC5 now also has the closed ticket. It passed without a change of the code.
- After the corrections, all tests ran again in four parts, each in its own copy and database: 727 tests, 0
  failures (170, 147, 208, and 202). The format, the compiler with warnings as errors, the build of the assets,
  and the look for secrets in the Git history passed too.

## The pages

The time of a page in milliseconds. Two servers, one with the old code and one with the new code, had the same
database: 12 repositories with 300 tickets, and one run with 7 attempts. Both were in development mode. The
requests went to both servers in turns.

| Page | Old, median of 80 | New, median of 80 | Change |
|---|---|---|---|
| Home | 40.9 | 42.6 | +4% |
| Tickets | 92.1 | 95.7 | +4% |
| One ticket | 38.8 | 40.6 | +5% |

Three rounds of 20 requests before that gave medians that moved more than this, because the computer had other
work: Home from 41.7 to 133.3 with the old code, and from 41.7 to 45.6 with the new code. Each increase in the
table is below the limit of 10%.

Chromium opened Home and the ticket at 1280 and at 375 pixels. No page was wider than the screen, the pages gave
no error in the console, and they loaded nothing from another server. The same browser got the status 401 from
`/api/status`, because it has no key.

| Picture | What it shows |
|---|---|
| [home-1280](home-1280.png), [home-375](home-375.png) | Home, with one question |
| [ticket-1280](ticket-1280.png), [ticket-375](ticket-375.png) | A ticket whose agent works at step 7 |

## The command

[status.txt](status.txt) and [show.txt](show.txt) have the output of `bin/koba` in another folder, with its own
home folder and its own port. The state and the step of the ticket are the same as in the pictures. The version
is `0.22.1`, because the release comes later.

## Not tested

- Koba with the real data of the owner, and the real key file. The server for the pages had its own home folder.
- A second user of this computer, and a real proxy or `tailscale serve`. The tests send their headers.
- `mise run verify` as one command. Its parts ran: the format, the compiler with warnings as errors, and all
  tests. The build of the assets ran before the change, which touches no asset. The look for secrets ran on the changed folders, and not on the Git history.

## Found

One early version of a test gave an empty `KOBA_PORT`. The command then used the port 4150, and sent one read with
a synthetic key to the Koba of the owner. This Koba has no API yet and answered 404. The test does not do this now.
