# In a worktree, Git gives its hooks GIT_DIR, and the tests of the `pre-push` hook would then
# write to the real repository in place of their temporary ones.
for {"GIT_" <> _ = name, _} <- System.get_env(), do: System.delete_env(name)

# Each run has its own folder for temporary files, outside each Git repository.
folder = Koba.FolderFixture.start_run!()
ExUnit.after_suite(fn _ -> File.rm_rf(folder) end)

# `assert_receive` waits 100 ms by default. That is too short on a computer with much other work. A message
# that comes ends the wait at once, so only a test that fails takes longer.
# With KOBA_TEST_RESULTS, each test also writes its result to a file. See test/support/test_results.ex.
ExUnit.start(assert_receive_timeout: 5_000, formatters: Koba.TestResults.formatters())
Ecto.Adapters.SQL.Sandbox.mode(Koba.Repo, :manual)
