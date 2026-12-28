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
| `versions` | K37-AC3 | **One check fails.** See "Open advisories" |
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

`trivy` finds nothing in both images on both platforms, and nothing in `mix.lock`. `mix hex.audit` finds 7 advisories
from 2026-12-26 in two packages that Koba has since K29:

| Package | Advisories | Corrected in | 7 days old on |
|---|---|---|---|
| `ash` 3.42.1 | CVE-2026-133554 (high), CVE-2026-140865, CVE-2026-147603, CVE-2026-147785, CVE-2026-155842 (medium), CVE-2026-154312 (low) | 3.43.0, from 2026-12-26 | 2027-01-02 |
| `ash_json_api` 1.8.0 | CVE-2026-154051 (medium) | 1.9.0, from 2026-12-26 | 2027-01-02 |

So the two rules of the ticket, 7 days and no advisory, are not possible together before 2027-01-02. Each advisory
needs a policy, a field policy, a bulk action, a relationship route, or a filter of a request. `Koba.Api` has none of
them, and `/api` needs the session of the owner. The owner decides before the release.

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

## The tests

- `mise run verify` passes with 1,045 tests. An earlier run at the same time as the proof with containers had one
  failure: a test of the connector gives Git a short limit, and the computer was too slow. It passes alone and in the
  next complete run.
- All tests also pass with Erlang 28.5.0.10, the version in the image. They ran on macOS and not in the image, because the
  image has no test program.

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
