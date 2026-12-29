# K73 control preview

The first focused test failed because the preview did not exist. Four synthetic tests then passed.

```sh
KOBA_TEST_DATABASE=koba_test_control ERL_FLAGS='+S 2:2 +SDcpu 2 +SDio 2' \
mise exec -- mix test test/koba/control_preview_test.exs
```

`mix koba.control` reads an explicit local registry and prints a scoped policy preview. It writes no
file and starts no agent. `policy_allows` is a configuration result. `authentication: not_checked`
and `executable: false` prevent treating it as approval or an executable control. A later control
needs a verified person and node, current policy, explicit approval and a separate execution boundary.
