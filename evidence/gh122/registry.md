# K71 workspace registry

The focused tests use synthetic workspaces, nodes, repositories and private temporary files. They do
not change an operational database, tracker, credential, worktree or computer. The first run failed
before the registry and page existed.

```sh
KOBA_TEST_DATABASE=koba_test_workspaces ERL_FLAGS='+S 2:2 +SDcpu 2 +SDio 2' \
mise exec -- mix test test/koba/workspace_registry_test.exs test/koba_web/live/repositories_live_test.exs
```

The registry has stable workspace IDs, named roots and content-addressed configuration versions.
A saved assignment can retain an earlier version. An import preview reports duplicate names and root
collisions. A repeated import does not replace a policy. Local Settings can change a repository only
for a root of the current computer and against the reviewed version. CLI writes use an exclusive lock.

This registry is not connected to the operational database, credentials, dispatch, API or MCP. The
current single-workspace configuration is unchanged. Tracker account references and other policy must
be set explicitly before any future integration. No multi-tenant execution is claimed here.
