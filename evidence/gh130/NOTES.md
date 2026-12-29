# Issue 130. Agent profiles

Date 2026-12-29. All inputs are synthetic. The tests used an isolated PostgreSQL database on port 54392.
The first tests failed because the page and the module were missing.
The first admission test found that the runner discarded a policy refusal. The runner now reports the refusal.

```sh
MIX_ENV=test mise exec -- mix test test/koba/profiles_test.exs test/koba_web/live/models_live_test.exs test/koba/models_test.exs --seed 0 --timeout 180000
```

23 tests passed. They cover the K50 model choices, profile validation, preview, a stale result and missing access.
They also cover policy changes, duplicate claims, prior charges, a failed admission and an unsafe resume.
The reservation belongs to an attempt. The same ticket budget covers earlier runs.
The form rejects a visitor's event. The preview changes no run or reservation.

The evidence is from the test database. The concurrency test uses two tasks on the shared SQL sandbox.
It does not measure contention between independent database connections.
The migration applied to the test database after the rollback of its original empty file.
The isolated test used a temporary no-op collector. The integration run must use the actual collector.

No real agent or account was used. The page checks recorded Claude results, which can become old before a start.
It cannot verify a current sign-in without another observation. A reserve limits admission, never a provider's charge.
The runner can use only Claude Code with its default account. Antigravity and Cursor can give a manual handoff.
Codex, Pi Durable and guest dispatch remain unknown. There was no browser run for this change.
