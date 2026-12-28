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

## Limits of this proof

- There was no `GITHUB_TOKEN`, so the read of the workspace shows an error, and there were no real tickets.
- The first test with the real provider and the real proxy is in
  [#58](https://github.com/NakamaDevs/koba/issues/58).
- `assent` does not refuse a token with an `iat` in the future or an `exp` that is not a number. Only the provider can
  sign such a token.
