# K36: Sign in to the server with the OpenID provider of the owner

Issue: [#74](https://github.com/NakamaDevs/koba/issues/74). Release: `v0.27.0`. State: released.

## Goal

Koba can run on a server behind a reverse proxy with HTTPS. There, the owner signs in with the OpenID provider that
the other private sites use. Nobody else gets in. On one computer, nothing changes.

## Decisions

**The server mode**

1. **`KOBA_SERVER=true` turns the server mode on.** Koba never finds it out by itself. It needs these settings of the
   environment, and `DATABASE_URL` and `SECRET_KEY_BASE` as before:

   | Setting | What it has |
   |---|---|
   | `PHX_HOST` | The `Host` name of the server, without `https://`, a port, or a path. Capital letters become small |
   | `KOBA_OPENID_ISSUER` | The address of the provider, exactly as the provider writes its `issuer` |
   | `KOBA_OPENID_SUBJECT` | The fixed subject ID (`sub`) of the owner. Not a name or an email address |
   | `KOBA_OPENID_CLIENT_ID` | The client of Koba at the provider |
   | `KOBA_OPENID_CLIENT_SECRET` | The secret of this client |

2. **Without one of them, Koba does not start.** It opens no port, and the error names each setting that is missing or
   wrong, but no value. An empty text is missing. The issuer must have `https://`. Only for a provider on the same
   computer, `http://` with `127.0.0.1`, `localhost`, or `::1` is good. `DATABASE_URL` must have a host and a database
   name, and no `#`, because the error of the database library shows the full address with its password. A release also
   needs `PHX_SERVER=true` to open its port, as each release of Phoenix.
3. **A forgotten setting cannot open the pages.** The build for production listens on all addresses, so it starts only
   with `KOBA_SERVER=true`. The other builds show their errors in the page, so they refuse `KOBA_SERVER=true`. Each
   value other than `true` is an error in each build. A test sets the mode inside the program.
4. **No setting turns the sign-in off in the server mode.**
5. **On one computer, K17, K26, K29, and K34 stay as they are,** with all their tests. The addresses of this spec are
   not there: they give the status 404, as before.

**What a request needs**

6. **One check comes before all sockets, plugs, and routes.** A new route is then closed until this spec names it. In
   the server mode, the check has this order:

   | Request | Answer |
   |---|---|
   | `GET /health`, with each `Host` | 200 and the text `ok`. No version, name, or number |
   | Another `Host` than `PHX_HOST` | 403, without a text |
   | `/computer` and below | The rules of the connector (decision 21) |
   | A static file, `/sign-in`, and `/sign-in/callback` | The file or the sign-in |
   | Each other one with the session of the owner | The page or the data |
   | `GET` of a page without a session | To `/sign-in`, with the address of the page |
   | Each other one without a session | 401, without data. It does not say if the address exists |

7. **The check trusts only the session.** The address of the request, the headers of a proxy, and a Tailscale name give
   no right. The header for HTTPS (`x-forwarded-proto`) only decides if Koba sends the browser to HTTPS.
8. **Each live page also checks the session** when it starts, because a move between pages makes no new request.
9. **Other private sites can be on the same domain, so a cookie is not sufficient.** With the session, Koba refuses an
   `Origin` that is not `https://PHX_HOST` for live connections, `/api`, and `/hooks`. A live connection and each
   request there that is not a `GET` must have an `Origin`. A form of a page has the CSRF token as before.
10. **The API and MCP use the session, and not the key of K29.** The server makes no key, and a key in a request gives
    no right.

**The sign-in**

11. **OpenID Connect with the code flow, PKCE (`S256`), `state`, and `nonce`, through `assent` 0.4.0** with `Req`. This
    version is from 2026-11-07 and has no open advisory. `mix.exs` pins it exactly. PKCE and the `nonce` are off by
    default there, so Koba turns them on. Koba sends the secret with `client_secret_basic`, and in no other way. Koba
    writes no cryptography.
12. **`/sign-in` has one button, "Sign in".** It does not start by itself, so "Sign out" does not sign in again. The
    only scope is `openid`, and the address for the provider is `https://PHX_HOST/sign-in/callback`.
13. **Koba accepts an answer only when all of these are true:** this browser started it at most 10 minutes ago, the
    `state` and the `nonce` are the same, the signature is `RS256` with a key of the provider, the issuer and the
    client are the ones of the settings, the token is not over, and it is at most 10 minutes old. One start is good for
    one answer.
14. **Then the `sub` must be exactly the one of the setting.** Another account sees "This account has no access". Koba
    stores and logs no `sub`, name, or email address of any account.
15. **The owner comes back to the page that they opened first.** This is a path of Koba with at most 2,000 bytes. It
    starts with one `/`, and has no `\` and no control character. For each other text, the owner goes to Home.
16. **The provider has 5 seconds for each answer.** Koba asks one time and follows no redirect. Without a good answer,
    the page says "The sign-in service does not answer. Try again later." Koba starts without the provider, and a
    session that exists continues.

**The session**

17. **A session ends 24 hours after the sign-in.** Use does not make it longer. The cookie is `__Host-koba`, with
    `Secure`, `HttpOnly`, and `SameSite=Lax`. It has a random identifier of 32 bytes, and the database has only its
    SHA-256 hash and its times. Each sign-in makes a new identifier and ends the old session of this browser.
    The page `/sign-in` alone, and a try that does not work, change nothing in a session that exists.
18. **"Sign out" ends the session of this browser.** Each open page of it goes to `/sign-in`, and its live connection
    closes in one second. The same occurs at the end of the 24 hours. A browser keeps no copy of an answer with data
    (`no-store`).
19. **Another issuer, client, or subject in the settings ends all sessions.** A session has a hash of these three.
20. **The page "Sign-ins" shows the time and the result of each try that came back from the provider:** "Signed in",
    "No access", "Refused", or "The service did not answer". A try without the `state` of this browser is not in the
    list. Koba keeps the newest 100 good ones and the newest 100 other ones, so wrong tries cannot push out a good one.
    "Sign-ins" and "Sign out" are in the menu only in the server mode.

**The connector**

21. **`/computer` accepts a connector from another address only in the server mode.** The `Host` must be `PHX_HOST`, and
    headers of a proxy are good. It still needs its own key or a code, and an `Origin` is still refused. The session
    gives no right there, and the key gives no right for the pages. The connector already needs `https://` and a
    correct certificate for such a server ([K34](k34-many-computers.md), decision 5).
22. **The signed-in owner can add, remove, and read a computer.** This right is now separate from the right to start
    work. On one computer, both have the same value as before.

**No agent and no program on the server**

23. **Koba starts no program there, until [#68](https://github.com/NakamaDevs/koba/issues/68).** The lowest functions
    that start a program refuse it, so a forgotten button cannot start one. This includes Git, `gh`, Rex, Claude,
    checks, and notifications.
24. **The server only starts the reads of GitHub and Linear.** It reads the workspace file and no clones. The tasks,
    the agents, the clean-up, the catalog, and the sessions do not start. The token comes only from `GITHUB_TOKEN`.
    Without it, the read fails with a text.
25. **Each start, stop, or answer is refused,** on the pages, in the API, and in MCP. The API gives the status 409 and
    the code `no_work_here`. The text is: "This server starts no agent and no program. Use Koba on your computer."
26. **The pages Plan, Agents, Tasks, Steps, Computers, and the page of a ticket show this text,** without the buttons
    that start, stop, answer, or change something there. "Read now" of the tickets stays.
27. **Agent sessions stay on their computers.** `/sessions` and the download refuse also the signed-in owner, and the
    page says why.

## Limits

- One owner, one provider, and only `RS256`. Passkeys, guests, invites, and a public address are for #57.
- "Sign out" does not sign out at the provider. A block of the account at the provider does not end a session of Koba
  before its 24 hours.
- Only the browser of a session can sign it out. To end all sessions, change `SECRET_KEY_BASE` and start Koba again.
- The command `koba` and an AI application have no sign-in, so they work only with a Koba on their own computer.
- The clock of the server must be correct. Koba permits no difference for the end of a token.
- The part of an address after `#` is lost at the sign-in.
- The image, the Compose file, the backup, and the settings page are for #58. That ticket also has the first test with
  the real provider and the real proxy.

## Criteria

All names, accounts, and keys are invented. The provider of the tests is a small server of the test, and it signs its
tokens with real RSA keys. No test uses port 4150, `koba_dev`, `~/.koba`, or a real Rex session. "The server" is Koba
in the server mode.

```gherkin
Scenario: K36-AC1 No data without a session
  Given the list of all routes and sockets, which the test reads from the program
  When a request without a session, or with a wrong or an old one, goes to each one with each of its methods
  Then no answer has data, and only the addresses of decision 6 are open
  And a live connection, long polling, and a hook are refused, and a new route in the list is also closed

Scenario: K36-AC2 The health address
  When something asks for /health, with the Host name of the server or another one
  Then the status is 200 and the text is only "ok"

Scenario: K36-AC3 Sign in and come back
  Given the owner opens a page with a query, and has no session
  When the owner signs in with the account of the setting
  Then the owner is on this page with this query, and the request to the provider had PKCE, a state, and a nonce

Scenario: K36-AC4 An address of another site
  When the address to come back to is "https://example.test", "//example.test", "/\example.test", or has a tab,
    a new line, or more than 2,000 bytes
  Then the owner is on Home after the sign-in

Scenario: K36-AC5 Another account
  When another account of the provider signs in, also with the same name and email address as the owner
  Then the page says that this account has no access, and there is no session
  And its sub, name, and email address are not in the database or in a log

Scenario: K36-AC6 A wrong answer of the provider
  When the state, the nonce, the signature, the algorithm, the issuer, or the audience is wrong or missing
  Or the token is over or more than 10 minutes old, or the answer comes a second time, in another browser, or after
    10 minutes
  Then there is no session, and the page says that the sign-in did not work

Scenario: K36-AC7 Sign out
  Given two open pages of one session, and one page of another session
  When the owner presses "Sign out"
  Then the live connections of the first two close in one second, and get no more data
  And the old cookie gives no data, and the other session continues

Scenario: K36-AC8 The end of a session
  Given a session that is used all the time
  When 24 hours are over, or Koba starts again with another issuer, client, or subject
  Then its open pages close, and its cookie gives no data

Scenario: K36-AC9 The provider does not answer
  When the provider is off, is slow, sends an error, a redirect, or a text that is not JSON, at the start or at the
    return
  Then the page says in plain words that the service does not answer, after at most 5 seconds for each request
  And there is no session, and a session that exists continues

Scenario: K36-AC10 The list of sign-ins
  Given a good sign-in and 150 wrong tries
  When the owner opens "Sign-ins"
  Then the page shows the good one and the newest 100 others, each with its time and its result, and no account

Scenario: K36-AC11 The settings
  When one setting of decision 1 is missing, empty, or wrong
  Then Koba ends before it opens a port, and the error names the setting and not its value
  And the build for production without KOBA_SERVER, another build with it, and another value than "true" also end

Scenario: K36-AC12 On one computer
  Given Koba without the server mode
  Then all tests of K17, K26, K29, K31, K33, and K34 pass without a change of what they expect
  And /health, /sign-in, and the page of the sign-ins give the status 404

Scenario: K36-AC13 No trust in an address or a header
  When a request without a session comes from 127.0.0.1, or has a header of a proxy, a Tailscale name, or the key of
    the API
  Then the server gives no data
  And a request with a session and another Host name is refused

Scenario: K36-AC14 A connector behind the proxy
  Given the server behind a proxy with HTTPS
  When a connector with a correct key or code connects with the Host name of the server and the headers of the proxy
  Then it is connected, and the page shows its state
  And a wrong key, no key, only a session, another Host name, or an Origin is refused
  And without the server mode, the same request is refused as before

Scenario: K36-AC15 The API and MCP
  Given the session of the owner
  Then a GET of /api gives the same data as on one computer, and a POST to /api/mcp with the own Origin gives the tools
  And a POST without an Origin, and each request with another one, also of the same domain, is refused

Scenario: K36-AC16 No program on the server
  Given false programs for each program that Koba uses, which write down each start
  When the server starts and works, and the owner sends each event of each page and each action of the API and MCP
  Then no program starts, and each action that needs one gives the text of decision 25
  And a test finds each place in the code that can start a program, and a place without the refusal fails it

Scenario: K36-AC17 The right for the computers
  Given the signed-in owner on the server
  Then the owner can add, read, and remove a computer, and cannot start work
  And the pages of decision 26 show the text, and /sessions says that the agent sessions stay on their computers

Scenario: K36-AC18 No secret in a text
  Given a log at the level debug
  When sign-ins work, fail, and end with an error in the process
  Then the secret, a code, a token, a verifier, and the identifier of a session are not in a log, a page, or the
    database

Scenario: K36-AC19 The texts
  Then README.md has the settings of decision 1, the address for the provider, and what the server does not do
  And CHANGELOG.md has a line, and no file has a name, an address, or a realm of a private server
```

## Proof

The tests have the identifiers in their names. `evidence/k36/NOTES.md` gets:

- the build for production behind a real reverse proxy with HTTPS on this computer, with an invented provider, an
  invented `Host` name, and a real connector process, for K36-AC3, K36-AC7, K36-AC11, K36-AC14, and K36-AC16;
- the sign-in, its errors, "Sign-ins", and a page with the text of decision 25 in a real browser, at 1280 and 375
  pixels.

Use an own database, home folder, and port. Rebase on `main` before the long proof, because #67 releases first.
