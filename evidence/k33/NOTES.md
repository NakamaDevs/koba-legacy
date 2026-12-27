# K33: evidence

2026-12-27. All tickets, runs, and keys are synthetic. No test used the port 4150, the key of the owner, or the
settings of an application.

## The packages

The advisories were read again on 2026-12-27 on `api.osv.dev`, before the change of `mix.exs`. `ash_ai` 1.5.6 and
`open_api_spex` 3.22.4 have none. `mix.lock` got only these two packages. `ash` 3.42.1 and `ash_json_api` 1.8.0 did
not change.

## The tests

`test/koba_web/mcp_test.exs` has a test for each criterion. K33-AC1 uses the MCP client of `ash_ai` with a real server
on a free port of 127.0.0.1, for the revision 2026-07-28 and for 2025-11-25 with `initialize`.

**The tests can fail.** For a moment, three protections were off: the check of `_json`, `ToolInput`, and the catch of an
exception. Then 6 of the 14 tests failed: K33-AC1, AC4, AC9, AC10, AC11, and AC12. With the protections, all 14 pass.

**The tests found one defect.** The error of a tool began with the name of a module of Koba, because Ash adds it to the
message. `Koba.Api.Refused` now gives only the code and the text.

The code of the tools came before the first run of their tests, so nobody saw these tests fail without the code.

**The parts of `mix precommit` ran:** the compiler with warnings as errors, no unused package, the format, and all 835
tests in three parts at the same time, each with its own database. Two tests failed. K2-AC5 needed the stylesheet,
which another command still built. K30-AC3 permits a start of `sh` only in the fixture of the API, so the start in
K33-AC14 moved there. After this, one run of all tests passed: 835 tests, 0 failures.

## Not done in step 7

- **The run of an official MCP client.** The permission check of Claude Code refused the command that makes a separate
  synthetic server, and it gave no reason. So `client.txt` does not exist. The trial in the spec used the two
  official clients, but not with this code.
- **The look at the page of a started ticket in a browser.** It needs the same server. This change has no change of a
  page.
- **Claude Code itself with `headersHelper`.** A test runs the command of `README.md` with `sh` and checks its JSON.
- **The time of Home and of one ticket** before and after the new packages.
