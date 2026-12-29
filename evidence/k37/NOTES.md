# K37, part 1: evidence

2026-12-28, on a Mac with Apple Silicon, OrbStack, Docker 29.8.2, and Compose 5.5.0. All names, accounts, keys, and
projects are invented. No test used the port 4150, `koba_dev`, `~/.koba`, or a real session of Rex. The tests of
`mise run verify` use new databases in the local PostgreSQL. No image went to a registry.

## The proof with containers

`mise run verify:server` builds the images and starts all parts. A name runs only one part, for example
`mise run verify:server data`.

| Part | Criteria | Result |
|---|---|---|
| `images` | K37-AC1, K37-AC2 | Pass, on `linux/arm64` and `linux/amd64` |
| `versions` | K37-AC3 | Pass, with the 8 advisories that the owner permitted. See "Open advisories". #80 removed the 8 exceptions later, and this part did not run again after that |
| `safe` | K37-AC4 to K37-AC8 | Pass, without one line of K37-AC8. See below |
| `data` | K37-AC9 to K37-AC13 | Pass |
| `proxy` | K37-AC14 to K37-AC16 | Pass |
| The end of each run | K37-AC19 | Nothing of the proof stays, also after `TERM` in the middle |

**Not proven: one line of K37-AC8.** A container on the network of the proxy could reach the address of the database.
OrbStack does this with each two networks, also with two empty ones without Koba. Docker on Linux separates them with
its firewall. So this line needs a check on the real server, after the first deploy:

```sh
docker compose exec db hostname -i
docker run --rm --network NETWORK_OF_THE_PROXY alpine:3.25.1 nc -z -w 3 ADDRESS 5432; echo $?
```

The second command must not give `0`. Here, this is proven: the database is only on the internal network, the name
`koba-db` is not known on the network of the proxy, a wrong password gets no data, and `app` uses its own database.

## Open advisories (K37-AC3)

`trivy` found nothing in both images on both platforms, and nothing in `mix.lock`. `mix hex.audit` found 8 advisories.
7 are from 2026-12-26, in two packages that Koba has since K29:

| Package | Advisories | Corrected in | 7 days old on |
|---|---|---|---|
| `ash` 3.42.1 | CVE-2026-133554 (high), CVE-2026-140865, CVE-2026-147603, CVE-2026-147785, CVE-2026-155842 (medium), CVE-2026-154312 (low) | 3.43.0, from 2026-12-26 | 2027-01-02 |
| `ash_json_api` 1.8.0 | CVE-2026-154051 (medium) | 1.9.0, from 2026-12-26 | 2027-01-02 |

So the two rules of the ticket, 7 days and no advisory, are not possible together before 2027-01-02. The owner decided on
2026-12-28 that 0.28.0 comes before the update. [#80](https://github.com/NakamaDevs/koba/issues/80) makes the update.

### The advisory of `mint`

Step 11 found it on 2026-12-28 with `mix hex.audit`. **The owner permitted it on the same day.** The question was if 0.28.0 can be
released with this open advisory, and the answer was: "Release before the update". #80 also makes this update.

| Package | Advisory | Corrected in | 7 days old on |
|---|---|---|---|
| `mint` 1.12.1 | CVE-2026-155482 (medium), from 2026-12-28 | 1.12.2, from 2026-12-28 | 2027-01-04 |

- **The defect:** `content-length` of an answer can have about 262,000 digits. `String.to_integer` in
  `deps/mint/lib/mint/http1/parse.ex:106` and the subtraction in `deps/mint/lib/mint/http1.ex:997` then use much CPU. A bad
  server can keep up to one core busy for each connection. It gets no data, and the memory stays small.
- **The same defect is in HTTP/2, and Koba does not use HTTP/2 there.** `content_length` of `Mint.HTTP2`,
  `deps/mint/lib/mint/http2.ex:2673`, makes the number for each answer (`:2669`) and each `PUSH_PROMISE` (`:3095`). `Req` has
  `@default_protocols [:http1]` (`deps/req/lib/req/finch.ex:2`). No file in `lib/` or `config/` sets another protocol: the only
  `connect_options` are the time limit in `lib/koba/sign_in/http.ex:37`. `req_llm`, a package of `ash_ai`, also has only
  `:http1` (`deps/req_llm/lib/req_llm/application.ex:4`), and no code of Koba calls it.
- **Koba reaches this code.** `Req` uses `mint` for each request. But only the server that Koba asks can use the defect. No
  visitor of Koba, no connector, and no request to `/api` or `/mcp` can.
- **These are the servers:** `api.github.com` (`lib/koba/github/client.ex:290`, `lib/koba/planner/tracker.ex:210`),
  `api.linear.app` (`lib/koba/linear/client.ex:237`), the OpenID provider (`lib/koba/sign_in/http.ex`), and the
  `discord.url` of `koba.json` for a report. All addresses are `https://`, or `http://` on the same computer for the provider.
- **The limits:** a request to the provider ends after 5 seconds. The other ones have only a limit for each part of an
  answer. `app` has a limit of CPU in the Compose file.
- Version 0.27.1 on `main` has the same `mint`. This ticket did not change it.

### Can Koba reach a defect of the 8?

Not the 7 of `ash` and `ash_json_api`. It reaches the one of `mint`, but only a server that Koba asks can use it. The text
of each advisory is from `api.osv.dev`, and the lines are the ones of the locked versions in `deps/`.

| Advisory | The function with the defect | Can Koba reach it? |
|---|---|---|
| `ash` CVE-2026-133554 | `strict_check(nil, ...)` of `Ash.Policy.FilterCheck`, `ash/lib/ash/policy/filter_check.ex:67`. Without an actor, `forbid_if` does not forbid | No. Only a policy calls it. `Koba.Api.State` and `Koba.Api.Tools` have no authorizer and no policy (`state.ex:3`, `tools.ex:6`) |
| `ash` CVE-2026-140865 | `run` of the bulk create, update, and destroy: `ash/lib/ash/actions/{create,update,destroy}/bulk.ex`. They return private fields | No. All 12 actions are generic, `action NAME, :map` (`state.ex:19-66`, `tools.ex:22-59`). So `ash_ai` goes to `run_generic` (`execution.ex:103`), and not to its bulk update and destroy (`:570`, `:599`) |
| `ash` CVE-2026-147603 | `add_keysets` of `Ash.Actions.Read`, `ash/lib/ash/actions/read/read.ex:3462`. The cursor of a page has a hidden value | No. It needs a read action with pages and a field policy. Koba has no read action, no field, and no data layer |
| `ash` CVE-2026-147785 | `parse_predicates` of `Ash.Filter`, `ash/lib/ash/filter/filter.ex:5563`. `at_path` in a filter reads a private field | No. It needs `filter_input` with the text of a request. No code of Koba calls it, the packages call it only for a read or a relationship, and a filter of a request never gets to Ash (see below) |
| `ash` CVE-2026-154312 | `load` of `Ash.Type.Struct`, `ash/lib/ash/type/struct.ex:278`. It returns private fields of a record | No. It needs an action that returns `:struct` with `instance_of`. All actions of Koba return `:map` |
| `ash` CVE-2026-155842 | `run` of `Ash.Actions.Update.UpdateMany`, `ash/lib/ash/actions/update/update_many.ex:33` | No. Only `Ash.update_many` calls it. No code in `lib/`, `ash_ai`, or `ash_json_api` does |
| `ash_json_api` CVE-2026-154051 | `fetch_related` of the helpers, `ash_json_api/lib/ash_json_api/controllers/helpers.ex:901`, with the filter in line 915 | No. Only a `related` or `relationship` route calls it. Koba has 4 routes, all `route :get` for a generic action (`lib/koba/api.ex:25-28`) |
| `mint` CVE-2026-155482 | `content_length_header` of `Mint.HTTP1.Parse`, `mint/lib/mint/http1/parse.ex:104`, `decode_body` of `Mint.HTTP1`, `mint/lib/mint/http1.ex:994`, and `content_length` of `Mint.HTTP2`, `mint/lib/mint/http2.ex:2673`. A long number uses much CPU | Only from a server that Koba asks. The function of HTTP/2 is not used, because `Req` has only HTTP/1. The servers and the limits are in "The advisory of `mint`" |

**The parameters of `/api`.** `KobaWeb.Api` makes a new query before Ash gets the request (`lib/koba_web/api.ex:184`). Only
`repository` of `/api/tickets` stays, as a text. All headers are removed. So `filter`, `sort`, `fields`, `include`, and
`page` never arrive. For the addresses that act, `Koba.Api.Act.check/2` accepts only the fields that Koba knows.

**AshAi and MCP.** `KobaWeb.Mcp` removes the query and all headers except `accept` and `mcp-*`, and gives the package 5 tools
and no resource (`lib/koba_web/mcp.ex:28-55`). All 5 are generic actions. `Koba.Api.ToolInput` accepts only the field `input`
with the arguments of the tool (`lib/koba/api/tool_input.ex:22-37`), so `filter`, `sort`, and `load` are errors. `ash_ai` 1.5.6
has no open advisory.

These tests keep it so: "K31-AC18 K33-AC2 the domain has the actions of the API and of the tools" in
`test/koba/api_test.exs` permits only generic actions that return a map, no field, no relationship, no data layer, no
authorizer, and only the 4 routes. "K29-AC2 a filter, a sort, or a selection changes nothing" is in
`test/koba_web/api_test.exs`. So the code did not need a correction.

`scripts/server/versions.sh` permitted exactly these 8, for these three versions. With invented answers of `mix hex.audit`,
these gave a failure: another version, one more advisory, another form of a line, a retired package, and no network.

**After #80:** `mix.lock` has `ash` 3.43.0, `ash_json_api` 1.9.0, and `mint` 1.12.2, which correct the 8 advisories.
`scripts/server/versions.sh` permits no advisory since #80: each result of `mix hex.audit` other than success is a
failure. The part `versions` of `mise run verify:server` did not run again after this change, so its result with the
new packages is not in this file yet.

## The workflow that publishes the images (K37-AC20 to K37-AC22)

**Not proven yet: a real run on GitHub.** The workflow can start only when it is on `main`, and it needs the release. So
its first run is after the release of 0.28.0. Until then, nobody has tested the token for `ghcr.io`, the answers of this
registry, the push, the attestation, and `gh attestation verify` for these images.

This is proven here, on 2026-12-28:

- `actionlint` 1.7.12 finds nothing in `image.yml`, and `shellcheck` 0.11.0 finds no error in `image.sh`.
- `image.sh build` made both images for `linux/arm64`. `image.sh start` started them, `GET /health` gave `ok` on the network
  of the proxy, and nothing stayed after it. This passed with Compose 5.5.0 and with 2.38.2, the version of the runner. So
  the guide now needs 2.38 and not 2.40.
- `test/koba/image_workflow_test.exs` runs `check`, `publish`, and `verify` with false programs. Nothing was published.

| Action | Version | Date |
|---|---|---|
| `actions/checkout` | 7.0.1 | 2026-07-20 |
| `actions/upload-artifact` | 7.0.2 | 2026-10-07 |
| `actions/download-artifact` | 8.0.2 | 2026-10-07 |
| `actions/attest` | 4.2.2 | 2026-08-04 |

After the first run, look at these points:

1. The summary has both digests, and `gh attestation verify` of the guide is good on another computer.
2. A second run with the same tag stops, and says that the tag exists.
3. GitHub makes a new package private. The owner decides if both become public. This cannot be undone.

## The versions

| Image or package | Version | Date |
|---|---|---|
| `alpine` | 3.25.1 | 2026-12-16 |
| `postgres` | 18.7-alpine3.25 | 2026-12-17 |
| `hexpm/erlang`, only for the build | 28.5.0.10-alpine-3.25.1 | 2026-12-16 |
| Elixir, the official zip with its SHA-256 | 1.19.5 | The version of `mise.toml` |
| `busybox`, `busybox-binsh`, `ssl_client` | 1.38.0-r13 | 2026-12-17 |
| `krb5-libs`, `libstdc++`, `libncursesw`, and `git` for the build | See the `Dockerfile` | Before 2026-12-21 |

This ticket adds no Hex package. `caddy` 2.11.9 is only the proxy of the proof, and it has open advisories.

The complete proof ran on the code of #74 (`c68ec3d`) with this change. It had 112 good checks, 1 failure
(`mix hex.audit`), and 1 line that this computer cannot check. After it, `images` got the check that Markdown works on
both platforms, and this part passed again. Version 0.27.0 changed only the version and `CHANGELOG.md`.

**After the rebase on `5bbcc2b` (K38),** the images, the Compose file, `back.sh`, and `Koba.Release` did not change. So the parts
`images`, `safe`, `data`, and `proxy` did not run again. The part `versions` ran again, with new builds for both platforms,
and all its checks pass. A first run of it had the failure "these are gone": the author had removed two tags of the test
of the workflow during it.

**After the corrections of the review,** `back.sh`, `data.sh`, and `proof.sh` changed. So the part `data` ran again, and all its 53
checks pass, with the two for K37-AC19. The images and the Compose file did not change, so the other parts did not run
again. The review and this run found:

- With `dash`, a lost connection during `back.sh` left Koba stopped. Now the old app starts again. This test sent `HUP` only
  to the shell, so it missed the next defect.
- The check of the order of K37-AC11 also passed without a start of `backup`. Now it fails then.
- The first run of the corrected part failed. The part for K37-AC12 had deleted a row of `schema_migrations`, so `migrate`
  failed, and `app` did not run before the way back. So the old line "app did not stop" proved nothing. Now `app` must be
  healthy first.
- This failed run was stopped, and one container stayed. Compose was replacing it, and then its name starts with a number.
  Now the end of `proof.sh` also knows this name. The pattern is tested with four names, but no new run was stopped at
  this moment.

**After the second review,** only `back.sh` and its tests changed. So only the part `data` ran again, and all its checks pass:
80, with the two for K37-AC19. A terminal sends `HUP` or `INT` to all programs of the script, and `docker compose run` sends it
on to its container. So a lost connection ended `migrate` and `restore`, and then no Koba ran, or the old app started.

- Now both containers start without the terminal. `back.sh` waits for their end, and the number of the database decides
  which app starts.
- The part `data` sends `HUP` and `INT` to the group of all programs, with `dash` and a closed output. Each signal comes
  at three moments: when Compose stops `app`, when the database `koba_restore` is there, and when `migrate` works. Before the
  restore, version 2 ran again (status 129 and 130). Later, the way back ended with 0, version 1 was healthy, and all
  3,000,000 rows of the backup were there.
- A signal during the stop of `app` had one more defect, from reading: Docker goes on with the stop, so a start at once does
  nothing. Now `back.sh` waits for the end of the stop first.
- The new tests found two more defects without an output. `bash` 3.2 put the text of a failed `echo` into the next
  `$(...)`, and `back.sh` then waited without an end. With `dash`, a good way back ended with the status 1.
- The old `back.sh` fails 4 of the tests for K37-AC13. 4 wrong changes of the new one, one by one, each made a test fail.
- Not tested: a real terminal that closes, a new start of the server in the middle, and Docker without an answer with real
  containers. The false `docker` of `server_files_test.exs` tests the last one.

## The tests

- **The workflow is back** (2026-12-28). The owner first answered "Take it out" to the question of Koba, because the question did
  not say that the deploy needs this file (#95). On the same day, the owner approved the workflow again, for its own change
  after 0.28.0. The files are the reviewed ones of the commit `1319006`.
- **Three tests no longer depend on the speed of the computer** (commit `2dc507b`, 2026-12-28). They failed at a load of more
  than 100, and this stopped the push. No code of Koba changed:
  - `test/koba/connector_test.exs` waited 5 seconds for the state of the connector. It now waits up to 30 seconds.
  - `test/koba/release_test.exs` (K37-AC9, K37-AC10) gave a new Erlang 15 seconds for its start. It now gives 120 seconds.
  - `test/koba/command_test.exs` (K32-AC1) compared the time with 100 ms. Now one look takes 5 seconds in this test, and the
    fastest run must take less. Without the signal in `priv/run.pl`, for one trial only, this test failed: its 20 runs did not
    end in the 60 seconds of a test. With the signal, all 27 tests of the three files pass at a load of about 40.
  - `mise run verify` passes with these tests on 2026-12-28, at a load of 55 to 74: 1,080 tests, 0 failures. The images, the
    Compose file, `back.sh`, and the proof scripts did not change, so the containers did not run again.
- **After the correction of the guide for Dokploy,** `mise run verify` passes on 2026-12-28: 1,080 tests, 0 failures. The new test for
  K37-AC18 failed before the correction. The source of Dokploy, read on this day, deletes the folder of the service at each
  deploy and writes `docker-compose.yml` again. No test ran on a real Dokploy. The images, the Compose file, `back.sh`, and the
  proof scripts did not change, so the containers did not run again.
- **Without the workflow of GitHub,** `mise run verify` passes on 2026-12-28: 1,079 tests, 0 failures. The 12 tests of the workflow are
  gone. The images, the Compose file, `back.sh`, and the proof scripts did not change, so the containers did not run again.
- **On the commit `416640c`,** with the longer limit of the store, `mise run verify` passes on 2026-12-28: 1,091 tests, 0 failures.
- **After the answer of the owner for `mint`,** the part `versions` ran again on 2026-12-28, with new builds for both platforms. All its
  6 checks pass, and the two for K37-AC19. With invented answers of `mix hex.audit`, another version of `mint`, another
  advisory of it, and another form of its line each gave a failure. The images, the Compose file, and `back.sh` did not
  change, so the other parts did not run again. `mise run verify` with this change passes: 1,091 tests, 0 failures.
- **The local checks failed one time on 2026-12-28,** at a load of about 60: `test/koba_web/api_test.exs:495` stopped in its setup,
  after 5 seconds in `Koba.Tickets.Store.save`. A save makes about 18 small writes, and Jido waits only 5 seconds for all of
  them. The real Koba has the same limit, and there the read of the repositories stops. The limit in `lib/koba/tickets/store.ex` is
  now 40 seconds. The new test in `test/koba/observer_test.exs` makes each write 0.4 seconds slower. It fails with the old limit.
  Jido and `runic` keep their own limits of 5 seconds for a part of a save, and a slower part is still an error.
  This correction is newer than the images of the proof, and the containers did not run again.
- **After the rebase on `18fd8be` (0.27.1),** `mise run verify` passes on 2026-12-28: 1,090 tests, 0 failures. `main` changed only
  tests, the version, and documents, so the images and the containers did not run again. This branch does not change
  `test/support/agent_fixture.ex` any more: the limit of 30 seconds is the one of `main`.

- After the corrections of the second review, `mise run verify` passes: 1,090 tests, 0 failures.

- After the corrections of the review, `mise run verify` passes: 1,089 tests, 0 failures. Two tests of K33 had often failed at
  a high load, also on `main`, after 5 seconds in `wait_for`. The limit is 30 seconds since 0.27.1. The cause is not proven.

- After the rebase and with the workflow, `mise run verify` passes: 1,087 tests, 0 failures. `mix precommit` before it had one
  failure at a load of about 400, in `test/koba/sign_in/provider_test.exs` of K36: a local answer took too long. This file
  passes alone and in the complete run.
- 7 wrong changes of the workflow and its script, one by one, each made a test fail.
- `mise run verify` passed with 1,045 tests before the rebase. An earlier run at the same time as the proof with containers had one
  failure: a test of the connector gives Git a short limit, and the computer was too slow. It passes alone and in the
  next complete run.
- All tests also pass with Erlang 28.5.0.10, the version in the image. They ran on macOS and not in the image, because the
  image has no test program.

## Acceptance of the release 0.28.0

2026-12-28, after the release. The checks of GitHub only read. **No Koba runs on the home server yet,** so these checks do not
show the real server.

- **The release:** the tag `v0.28.0` and `main` are the commit `af7be44`. The archive that GitHub gives for the tag has the
  same files as this commit. Without an account, the pages of `docs/server.md`, `README.md`, and `deploy/compose.yaml`
  answer with 200.
- **The containers:** `mise run verify:server` ran with all parts on this commit: 144 good checks, 0 failures, and 1 line that
  this computer cannot check. So it now also covers the new limit in `lib/koba/tickets/store.ex`. The line is the one of
  K37-AC8 about the address of the database. Nothing of the proof stayed.
- **The advisories:** `trivy` found nothing in both images on both platforms. `mix hex.audit` found only the 8 that the owner
  permitted. #80 is open for their update.
- **No image was found in a registry.** The container packages of the organization that this account can see have none for
  Koba.

Open until the first deploy, which needs the yes of the owner:

- The images in a registry, the DNS record, and the start on the home server.
- The line of K37-AC8, with the two commands in "The proof with containers".
- The sign-in with the real provider, a real connector through the real proxy, and no answer from outside the private
  network.
- A backup and the way back on the real server.

Part 2 of #58 is also open, so #58 stays open.

## Size and memory

- The image of Koba has 90 MB for `linux/arm64` and 94 MB for `linux/amd64`. The one of the database has 314 MB.
- After 5 minutes with one page and one connector, `app` used 279 MB of its 1 GB, and `db` used 53 MB of its 512 MB. So
  the limits of the spec stay.

## In a real browser

Chromium opened Koba through the proxy with HTTPS. The browser log had no error, and no page was wider than the screen.

- The sign-in: [1280](sign-in-1280.png), [375](sign-in-375.png)
- Computers, with a connector that came while the page was open: [1280](computers-1280.png), [375](computers-375.png)
- Repositories, without `github_owners`: [1280](repositories-1280.png), [375](repositories-375.png)

## What the proof found

- `docker compose -f` does not read `compose.override.yaml`. So `back.sh` goes to its folder and uses the normal rules of
  Compose.
- A file in the build had the rights of the computer that builds, and the user of the image could not read it. The
  `Dockerfile` now sets the rights.
- A `koba.json` whose `linear` is a text stopped the process that reads it. Now the page shows the error.
- Erlang starts in the emulator for `linux/amd64` only with `+JMsingle true`. The proof sets this flag only there. No
  test ran on a real computer with `linux/amd64`.
- In the proof, the network of the proxy has no way out. So Koba sent nothing to GitHub, and the tickets are invented
  rows of the database.

## The evidence of each criterion

| Criterion | Evidence |
|---|---|
| K37-AC1 | `test/koba/server_files_test.exs`, `scripts/server/images.sh` |
| K37-AC2 | `test/koba/server_files_test.exs`, `scripts/server/images.sh` |
| K37-AC3 | `test/koba/server_files_test.exs`, `scripts/server/versions.sh`, "The versions", "Open advisories", and "The tests" |
| K37-AC4 | `scripts/server/safe.sh` |
| K37-AC5 | `scripts/server/safe.sh` |
| K37-AC6 | `test/koba/server_files_test.exs` |
| K37-AC7 | `test/koba/server_files_test.exs`, `scripts/server/safe.sh` |
| K37-AC8 | `scripts/server/safe.sh`, without the line above that only the real server can show |
| K37-AC9 | `test/koba/release_test.exs`, `scripts/server/data.sh` |
| K37-AC10 | `test/koba/release_test.exs`, `scripts/server/data.sh` |
| K37-AC11 | `scripts/server/data.sh` |
| K37-AC12 | `scripts/server/data.sh` |
| K37-AC13 | `test/koba/server_files_test.exs`, `scripts/server/data.sh` |
| K37-AC14 | `scripts/server/proxy.sh`, and the pictures |
| K37-AC15 | `scripts/server/proxy.sh` |
| K37-AC16 | `scripts/server/proxy.sh` |
| K37-AC17 | `test/koba/config_test.exs`, `test/koba/workspace_test.exs`, `test/koba_web/live/repositories_live_test.exs` |
| K37-AC18 | `test/koba/server_guide_test.exs` |
| K37-AC19 | `test/koba/server_guide_test.exs`, `scripts/server/proof.sh` |
| K37-AC20 | `test/koba/image_workflow_test.exs` |
| K37-AC21 | `test/koba/image_workflow_test.exs` |
| K37-AC22 | `test/koba/image_workflow_test.exs`, `test/koba/server_guide_test.exs`. Not yet with GitHub |
