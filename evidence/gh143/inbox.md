# K79 local inbox

Six focused tests passed with synthetic messages, rules, workspaces and private temporary files.
The first test run failed before the inbox existed.

```sh
KOBA_TEST_DATABASE=koba_test_inbox ERL_FLAGS='+S 2:2 +SDcpu 2 +SDio 2' \
mise exec -- mix test test/koba/inbox_test.exs
mise exec -- mix koba.inbox --demo
```

The local inbox deduplicates a source and message ID. A conflicting replay cannot change the target.
A source rule, workspace revision, role, repository and work policy must match before a draft is made.
A saved draft checks the current rule and revision again. A private file uses an exclusive lock and an
atomic replacement. A stale lock requires inspection.

The caller supplies the source identity and trusted rules. This module does not authenticate a real
channel or sender. Results say `authentication: caller_asserted` and `executable: false`. No external
message was read or sent. No tracker ticket was created. A future transport must authenticate the
sender and check the scope and policy again at the write boundary.
