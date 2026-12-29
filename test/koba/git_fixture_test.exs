defmodule Koba.GitFixtureTest do
  # It changes variables of the whole run.
  use ExUnit.Case, async: false

  import Koba.GitFixture

  alias Koba.CheckpointFixture

  # These tests use only an outer repository of their own, and never the one of the checkout.
  setup do
    root = Path.join(System.tmp_dir!(), "koba-git-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)
    outer = repository!(Path.join(root, "outer"), "git@github.com:Example/outer.git")
    plain = Path.join(outer, "plain")
    File.mkdir_p!(plain)
    %{root: root, outer: outer, plain: plain, before: CheckpointFixture.snapshot(outer)}
  end

  for {name, arguments} <- [
        {"branch", ~w(branch feat/GH-5-five)},
        {"worktree add", ~w(worktree add -q -b feat/GH-6-six six)},
        {"commit", ~w(commit -q --allow-empty -m wrong)},
        {"remote add", ~w(remote add wrong git@github.com:Example/wrong.git)},
        {"config", ~w(config koba.wrong yes)}
      ] do
    test "K30-AC1 git #{name} fails in a folder without .git", context do
      error = assert_raise MatchError, fn -> git!(context.plain, unquote(arguments)) end

      assert {output, status} = error.term
      assert status != 0
      assert output =~ ~r/not (a git repository|in a git directory)/
      unchanged!(context)
      assert File.ls!(context.plain) == []
    end
  end

  test "K30-AC2 the variables of a hook do not lead to another repository", context do
    git = Path.join(context.outer, ".git")

    variables = %{
      "GIT_DIR" => git,
      "GIT_WORK_TREE" => context.outer,
      "GIT_INDEX_FILE" => Path.join(git, "index")
    }

    old = Map.new(variables, fn {name, _} -> {name, System.get_env(name)} end)
    on_exit(fn -> System.put_env(old) end)
    System.put_env(variables)

    new = repository!(Path.join(context.root, "new"), "git@github.com:Example/new.git")

    assert git!(new, ~w(rev-parse --absolute-git-dir)) =~ ~r"/new/.git\z"
    assert git!(new, ~w(log --format=%s)) == "first"
    unchanged!(context)
  end

  test "K30-AC3 a helper that starts Git with sh fails in a folder without .git", context do
    assert_raise MatchError, fn ->
      CheckpointFixture.checkpoint!(context.plain, CheckpointFixture.id(1), [%{id: "s"}])
    end

    unchanged!(context)
  end

  test "K30-AC3 no other file in test/ starts Git, or uses the folder of ExUnit" do
    files = Path.wildcard("test/**/*.{ex,exs}") -- ["test/support/git_fixture.ex"]
    assert "test/koba/git_fixture_test.exs" in files

    # The fixture of K29 starts bin/koba with sh, the tests of K37 deploy/back.sh and image.sh, and the test of K46
    # scripts/server.sh. They start no Git. Each other rule applies to them too.
    shell = ~r/System\.(cmd|shell)\(\s*"(\S*\/)?(ba|z)?sh"/

    permitted =
      ["test/support/api_fixture.ex"] ++
        Path.wildcard("test/koba/{server_files,image_workflow,server_script}_test.exs")

    wrong = [
      ~r/(System\.(cmd|shell)|Command\.run|os\.cmd)\(\s*\[?\s*["'](\S*\/)?git\b/,
      ~r/find_executable\("git"\)/,
      ~r/git -C "\$/,
      ~r/tag\s+(:tmp_dir|tmp_dir:)/
    ]

    found =
      Enum.filter(files, fn file ->
        text = File.read!(file)
        Enum.any?(wrong, &(text =~ &1)) or (text =~ shell and file not in permitted)
      end)

    assert found == []
  end

  # The files of the Git folder have its refs, its worktrees, and its configuration.
  defp unchanged!(context),
    do: assert(CheckpointFixture.snapshot(context.outer) == context.before)
end
