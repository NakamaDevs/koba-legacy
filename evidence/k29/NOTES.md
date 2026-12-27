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

- The real key file of the owner. The server for the pages had its own home folder. The real data came later:
  see "Acceptance on the real data".
- A second user of this computer, and a real proxy or `tailscale serve`. The tests send their headers.
- `mise run verify` as one command. Its parts ran: the format, the compiler with warnings as errors, and all
  tests. The build of the assets ran before the change, which touches no asset. The look for secrets ran on the changed folders, and not on the Git history.

## Found

One early version of a test gave an empty `KOBA_PORT`. The command then used the port 4150, and sent one read with
a synthetic key to the Koba of the owner. This Koba has no API yet and answered 404. The test does not do this now.

## Acceptance on the real data

2026-12-26, with the commit `91c9fcc` of the tag `v0.23.0`.

**The Koba of the owner on port 4150 does not have the API yet.** Its process started before the release, and its
checkout is 3 commits behind `origin/main`. `GET /api/status` gives 404, and `~/.koba/api-key` is missing. This
step only reads, so it did not update or start this Koba again.

So a second server had the released code on port 4199, with the real database. PostgreSQL permitted only reads in
each of its connections, and a test write gave `read_only_sql_transaction`. It had its own home folder with a new
key, and no background program, so it started no agent and read no tracker.

| Check | Seen |
|---|---|
| `koba status` in another folder | 0.23.0, the tickets that wait, the 2 agents that worked, and the repositories. Exit status 0 |
| Numbers of `/api/status` and of the real Home | The same on all 35 cards. The API has 72 repositories and 1,295 open tickets |
| State and step | The step is the same in the list, one ticket, the real page, and `koba show`, for 48 tickets: 31 of GitHub and 17 of Linear. The state is the same too, and each state has one text on the page |
| `koba show` for this ticket | The steps that started, with their tries, decisions, time, and cost |
| A ticket without a run, and one with an old run without steps | No run, and a run without a list of steps |
| No key, a wrong key, the key in the URL | 401 with the same text, for 3 addresses |
| Another `Host`, another `Origin`, `null`, 2 headers of a proxy | 403 |
| `POST`, `PUT`, `PATCH`, `DELETE` with wrong JSON | 405 |
| An unknown ticket, an unknown address, a blank repository | 404, 404, 400 |
| A filter, a sort, and fields in the URL | No change of the repositories |
| `--json` | The answer of the API for a closed ticket, byte for byte |
| Wrong arguments, no Koba, an unknown ticket, no key | Exit status 2, 3, 4, 5 |
| A proxy in the terminal that does not work | No effect |
| 51 answers | No key, no field for a message or an event, and no real path |

Two differences in the first comparison were not defects. The script read the step of an old run on one page, and
the ticket on this page had the step of the API. One answer had the invented path `/Users/a/inc` directly after
`-I`. The limits of the spec name such a path.

One ticket gave the status 500 at first, because the second server started without `Koba.Jido`, which reads the
saved tickets. The normal start of Koba always has it. With it, each ticket gave 200.

Not seen on the real data: an open question, because there was none, and the start of the real Koba with a new
key.

The last check came on 2026-12-27, after the start of the real Koba on port 4150 with v0.23.1. Koba made its key
with the mode 0600. `koba status` and `koba show` gave the real state, and a request without the key got 401.
