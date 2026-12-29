# K74. Local queue and a lost reply

2026-12-29. Base `6a1560cd2e679670297111282e8a156e74a9400b` with local changes.
Elixir 1.19.5, OTP 28.4.1, Jido 3.0.0-beta.3 and PostgreSQL on port 54392.
The test used a separate database and two Erlang schedulers.

- `MIX_ENV=test mix test test/koba/outbox_test.exs` gave six failures before the module existed.
  It then gave six tests and zero failures, seed 93826.
- `MIX_ENV=test mix koba.outbox --demo` recorded one attempt with state `unknown`.
- A second process ran `MIX_ENV=test mix koba.outbox --resume`.
  It found one receipt and state `delivered`. The receipt counted one write and the attempt stayed at 1.
- The tests cover permission changes, protected branches, stale revisions, duplicate requests,
  a second workspace, an outage during reconciliation, a conflicting receipt and a retry limit.

The test destination used a separate Jido record. It contacted no tracker or Git server.
The owner can see the stored intent and history. These records grant no permission for a real action.
