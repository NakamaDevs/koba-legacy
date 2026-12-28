# K36: evidence

2026-12-28. All names, accounts, keys, and codes are invented. No test used the port 4150, `koba_dev`, `~/.koba`, or a
real session of Rex. The proof with the build for production is from before the rebase on version 0.26.1. This version
changed only `CHANGELOG.md` and `mix.exs` after the old base.

After the rebase, all tests ran again. A review found that a `PHX_HOST` with capital letters gave no page a live
connection: Phoenix answered 403. `config/runtime.exs` now makes the letters small, and a test opens a real connection
with the settings of this file. `mise run verify`: status 0, 1,024 tests, 0 failures. The run before it had 2 failures in
`tasks_live_test.exs`, at a load of 25 to 35: a limit of 100 ms was too short. At a load of 7, these steps took 14 to
44 ms, here and on `main`.

The test of K36-AC18 looked only at the text of the redirect after a sign-in. It now reads the page after a good, a wrong,
and a broken sign-in, and the page "Sign-ins". None of them has a secret, so the code did not change. After this,
`mix precommit` ran in 3 parts with own databases: 1,024 tests, 0 failures. No page changed, so the pictures stay.

The review of step 10 found that `/sign-in` with a good session took this session out of the cookie of the pages. Another
open page then went to the sign-in at its next connection. `lib/koba_web/guard.ex` now keeps the session there. A new
test does this with real connections. It failed before the change, and it passes now. `README.md` now says that the
client needs `client_secret_basic`. After this, `mise run verify`: status 0, 1,025 tests, 0 failures. The build for
production and a browser did not run again, and no page changed.

## The build for production behind a proxy

A release of the build for production ran with an own home folder, port, workspace, and database. In front of it was
Caddy 2 in a container, with HTTPS and an own certificate authority. The provider was a small server with a real RSA
key, on the same computer. Chromium and the connector found `koba.example.test` only through their own settings. The
certificates, the keys, and the scripts are not in the repository.

False programs for `git`, `gh`, `rex`, `claude`, `codex`, `perl`, `iostat`, `vmstat`, `entire`, `mise`, `osascript`,
`docker`, and `terminal-notifier` came first in `PATH`, and each one writes its start to a file.

| Criterion | Result |
|---|---|
| K36-AC2 | `/health` gave 200 and `ok` through the proxy, and directly without HTTPS with each `Host`. Directly, `/sign-in` with the correct `Host` went to `https://`, and another `Host` got 403 |
| K36-AC3 | `/tickets?repos=example%2Frepo` went to the sign-in, and after it the owner was on this address. The cookie `__Host-koba` had `Secure`, `HttpOnly`, `SameSite=Lax`, and 24 hours |
| K36-AC5 | The other account saw "This account has no access" |
| K36-AC7 | The other open page of the session was at the sign-in 58 ms after "Sign out". The old cookie went to the sign-in. The other browser stayed signed in |
| K36-AC9 | A provider that is off and a slow one gave the text. The slow one took 5.07 seconds |
| K36-AC11 | Without `KOBA_SERVER` or one of the 5 settings of `PHX_HOST` and OpenID, the program ended with the status 1 and the name of the setting. It opened no port |
| K36-AC14 | A real connector process added itself with the code of the page and connected through the proxy. The page showed "Connected", and then its clone |
| K36-AC16 | The server started its reads, and the browser opened 12 pages. The file of the false programs was not there at the end |
| K36-AC18 | The log at the level info had no secret, `sub`, code of the provider, `state`, or code of the connector. The table of the tries had only results and times. The test does this at the level debug |

## The pages

In Chromium, at 1280 and 375 pixels:

- The sign-in: [1280](sign-in-1280.png), [375](sign-in-375.png)
- Another account: [1280](no-access-1280.png), [375](no-access-375.png)
- No answer: [1280](no-answer-1280.png), [375](no-answer-375.png)
- The list: [1280](sign-ins-1280.png), [375](sign-ins-375.png)
- Tasks with the text: [1280](tasks-1280.png), [375](tasks-375.png)
- Also [Agents](agents-1280.png), [Computers](computers-connected-1280.png), and [Sessions](sessions-1280.png)

The page Tasks is wider than a screen of 375 pixels, because of its table. The table has one column less here than on
one computer, and this ticket does not change its layout. No other page was wider.

## Acceptance of the release (step 19)

2026-12-28, 06:20 to 06:35 local time. The tag `v0.27.0`, `origin/main`, and the worktree were all on `160446f`. The
release is public and is the latest one.

**No real server has Koba yet.** The image and the first deploy are [#58](https://github.com/NakamaDevs/koba/issues/58).
The Koba of the owner on port 4150 is also not on this version: its program started at 03:05, before the release, and
its checkout has 0.26.1. The owner said not to touch this port, so this step sent no request there.

So a new clone of the tag, from GitHub, became a build for production. It ran behind Caddy 2 with HTTPS and a correct
certificate of an own authority, with an own port, home folder, and database. The provider was a new small server with
a real RSA key. `PHX_HOST` had capital letters. False programs in `PATH` wrote down each start on the server. After the
two corrections of the reviews, this was the first run of a build for production and of a browser.

| Check | Seen |
|---|---|
| K36-AC1, AC13 | The 22 lines of the route list, with up to 4 methods, and without a session, with a wrong cookie, or with a header of a proxy, a Tailscale name, and a wrong key: only `/health`, the sign-in, and the way to it answered. Live connections, long polling, and MCP gave 401 |
| K36-AC2 | `/health` gave `ok`, also with another `Host`. Another `Host` for a page gave 403 |
| K36-AC3 | The owner came back to `/tickets?repos=example%2Frepo`, with PKCE `S256`, `state`, and `nonce`. The page had a live connection, also with the capital letters. The cookie had `Secure`, `HttpOnly`, `SameSite=Lax`, and 24 hours |
| The correction of step 10 | `/sign-in` in a second page left the session. The first page connected again and stayed |
| K36-AC5, AC6 | Another account: "This account has no access". A wrong signature, `nonce`, audience, and issuer, and an answer used again: "The sign-in did not work" |
| K36-AC7 | The other page was at the sign-in 7 ms after the click ended, so the exact time is not known. It was less than one second in the first proof. The old cookie gave 302 for a page and 401 for a live connection and the API. The other browser stayed signed in |
| K36-AC8 | After a new start with the same settings, the session was good. With another subject, it was not |
| K36-AC9 | A slow provider gave the text after 5.1 s, and an error after 0.1 s. The session that existed continued, also while the provider was off |
| K36-AC10 | The list had 8 tries with a time and a result, and no account |
| K36-AC11 | Without each of the 8 settings, the program ended with the status 1 and the name of the setting, and with no open port. The same with an `http://` issuer and with `KOBA_SERVER=yes`. No value of a secret was in the text |
| K36-AC12 | The same tag without the server mode: the pages gave 200, and `/health`, `/sign-in`, its return, `/sign-ins`, and `/sign-out` gave 404 |
| K36-AC14 | A real connector added itself and connected through the proxy in about 1 s, and the page showed its clone. It came back after a new start of the server. A code used again was refused. "Remove" ended the connector |
| K36-AC15 | API and MCP gave data with the session. MCP without an `Origin`, and each request with another one, gave 403 |
| K36-AC16, AC17 | No false program started. 6 events of pages, `start` and `stop` in the API (409, `no_work_here`), and `start` in MCP gave the text of decision 25. Tasks, Plan, Agents, Steps, and Computers showed it. `/sessions` gave 403 and said why |
| K36-AC18 | No secret, cookie, code or key of the connector, or account was in the log at the level info or in a copy of the database |
| K36-AC19 | A search of the released files for the host, the domain, the client, and the subject of a private provider found nothing |

At 375 pixels, only Tasks was wider than the screen, as above. The only error in the browser was the 403 of `/sessions`.

In the first connector run, "Not all is known" stood at the clone. The false `perl` caused this. With the real one, the
text was gone.

**Not seen:** the return from an address of another site (K36-AC4), the real provider, the real proxy, a connector on
another computer, real tickets on the server, the page of a real ticket there, the end after 24 hours, and the version on
port 4150. The tests have K36-AC4, the page of a ticket, and the 24 hours.

The programs are stopped. The scratch folder and the databases `koba_acc_srv` and `koba_acc_one`, with only invented
data, are still there, because a safety check refused their removal.

## Limits of this proof

- There was no `GITHUB_TOKEN`, so the read of the workspace shows an error, and there were no real tickets.
- The first test with the real provider and the real proxy is in
  [#58](https://github.com/NakamaDevs/koba/issues/58).
- `assent` does not refuse a token with an `iat` in the future or an `exp` that is not a number. Only the provider can
  sign such a token.
