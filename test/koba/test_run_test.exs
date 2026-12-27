defmodule Koba.TestRunTest do
  use ExUnit.Case, async: true

  import Koba.GitFixture

  # The limit of PostgreSQL is 100, and 3 of them are not for a normal user.
  @connections 97
  @koba 10

  test "K30-AC6 the pool has a fixed size, and three runs leave connections for Koba" do
    pool = Koba.Repo.config()[:pool_size]

    assert pool == 8
    # A complete `mise run verify` has two halves, and each half has its own pool.
    assert 3 * 2 * pool + @koba < @connections
  end

  describe "the folder of a run" do
    setup do
      root = Path.join(System.tmp_dir!(), "koba-run-#{System.unique_integer([:positive])}")
      File.mkdir_p!(root)
      on_exit(fn -> File.rm_rf(root) end)
      %{root: root}
    end

    test "K30-AC4 two runs at the same time have different folders", %{root: root} do
      code = """
      run = Koba.FolderFixture.start_run!()
      %{tmp_dir: folder} = Koba.FolderFixture.folder(%{})
      IO.puts(run <> "\\n" <> folder)
      """

      runs = for _ <- 1..2, do: Task.async(fn -> elixir(["-e", code], root) end)

      [[one, first], [two, second]] =
        for {output, status} <- Task.await_many(runs, 60_000) do
          assert status == 0, output
          String.split(output, "\n", trim: true)
        end

      assert one != two
      assert Path.dirname(first) == one
      assert Path.dirname(second) == two

      for folder <- [first, second] do
        assert File.dir?(folder)
        refute String.starts_with?(folder, File.cwd!() <> "/")
      end

      File.rm_rf!(one)
      assert File.dir?(second)
    end

    test "K30-AC5 a run stops when its temporary folder is in a Git repository", %{root: root} do
      outer = repository!(Path.join(root, "outer"), "git@github.com:Example/outer.git")
      temporary = Path.join(outer, "temporary")
      File.mkdir_p!(temporary)

      assert {output, 1} = elixir(["test/test_helper.exs"], temporary)

      assert output =~ "#{temporary}/koba-test-"
      assert output =~ "is in a Git repository"
      # The run did not come to the start of ExUnit, and its folder is gone.
      refute output =~ "ExUnit"
      assert File.ls!(temporary) == []
    end
  end

  # A second Elixir, without mix and without a database.
  defp elixir(arguments, temporary) do
    code = Path.dirname(to_string(:code.which(Koba.GitFixture)))

    System.cmd("elixir", ["-pa", code | arguments],
      env: [{"TMPDIR", temporary}],
      stderr_to_stdout: true
    )
  end
end
