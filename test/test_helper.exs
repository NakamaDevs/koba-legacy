# In a worktree, Git gives its hooks GIT_DIR, and the tests of the `pre-push` hook would then
# write to the real repository in place of their temporary ones.
for {"GIT_" <> _ = name, _} <- System.get_env(), do: System.delete_env(name)

# Each run has its own folder for temporary files, outside each Git repository.
folder = Koba.FolderFixture.start_run!()
ExUnit.after_suite(fn _ -> File.rm_rf(folder) end)

# `assert_receive` waits 100 ms by default. That is too short on a computer with much other work. A message
# that comes ends the wait at once, so only a test that fails takes longer.
# With KOBA_TEST_RESULTS, each test also writes its result to a file. See test/support/test_results.ex.
#
# A test with the tag `docker` reads a Compose file with the program `docker`. A computer without this
# program, for example a virtual machine of Koba (#118), does not run such a test. ExUnit counts it as
# excluded, and its result in the file is `excluded`, so it proves no criterion there.
#
# A test with the tag `macos` starts a program that only macOS has. Another system does not run it.
exclude =
  if(System.find_executable("docker"), do: [], else: [:docker]) ++
    if(:os.type() == {:unix, :darwin}, do: [], else: [:macos])

ExUnit.start(
  assert_receive_timeout: 5_000,
  exclude: exclude,
  formatters: Koba.TestResults.formatters()
)

Ecto.Adapters.SQL.Sandbox.mode(Koba.Repo, :manual)
