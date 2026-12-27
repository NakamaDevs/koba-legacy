defmodule Koba.TestRunTest do
  use ExUnit.Case, async: true

  import Koba.GitFixture

  alias Koba.Command

  # The limit of PostgreSQL is 100, and 3 of them are not for a normal user.
  @connections 97
  @koba 10

  test "K30-AC6 the pool has a fixed size, and three runs leave connections for Koba" do
    pool = Koba.Repo.config()[:pool_size]

    assert pool == 8

    # A complete `mise run verify` has some parts, and each part has its own pool. K32-AC3 has the same limit.
    assert 3 * parts() * pool + @koba < @connections
  end

  describe "the parts of a run" do
    setup do
      root = Path.join(System.tmp_dir!(), "koba-parts-#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(root, "bin"))
      File.cp_r!("scripts", Path.join(root, "scripts"))
      on_exit(fn -> File.rm_rf(root) end)
      %{root: root}
    end

    test "K32-AC4 each file, also a new one, is in exactly one part", %{root: root} do
      files = ["test/koba/new_file_test.exs" | Path.wildcard("test/**/*_test.exs")]
      for file <- files, do: write!(root, file, "")

      divided = for part <- 1..parts(), do: files_of(root, part, parts())

      assert Enum.all?(divided, &(&1 != []))
      assert divided |> Enum.concat() |> Enum.sort() == Enum.sort(files)
    end

    test "K32-AC4 the times divide the files, and a file that is gone changes nothing", %{
      root: root
    } do
      write!(
        root,
        "scripts/test_times.txt",
        "# Times\n90 test/gone_test.exs\n9 test/b_test.exs\n"
      )

      for name <- ~w(a b c d), do: write!(root, "test/#{name}_test.exs", "")

      assert files_of(root, 1, 2) == ["test/b_test.exs"]
      assert files_of(root, 2, 2) == ~w(test/a_test.exs test/c_test.exs test/d_test.exs)
    end

    test "K32-AC4 a part without a file is an error, and Mix does not start", %{root: root} do
      mix!(root)
      write!(root, "test/a_test.exs", "")

      assert {output, 1} = part(root, 2, 2)
      assert output =~ "part 2 of 2 has no test file"
      refute File.exists?(Path.join(root, "mix.log"))
    end

    test "K32-AC4 K32-AC8 a part has its files, its status, and a new database", %{root: root} do
      mix!(root)
      for name <- ~w(a b), do: write!(root, "test/#{name}_test.exs", "")

      assert {_, 0} = part(root, 1, 2)
      write!(root, "status", "2")
      assert {_, 2} = part(root, 2, 2)

      assert [[one, "test", first], [one, "ecto.drop", _], [two, "test", second], last] =
               for(
                 line <- String.split(read(root, "mix.log"), "\n", trim: true),
                 do: String.split(line, " ", parts: 3)
               )

      assert [^two, "ecto.drop", _] = last
      assert first == "--warnings-as-errors test/a_test.exs"
      assert second == "--warnings-as-errors test/b_test.exs"
      assert one != two
      for name <- [one, two], do: assert(String.starts_with?(name, "koba_test_verify_"))
    end

    test "K32-AC4 verify and checks:test run all parts, and a failed part stops them", %{
      root: root
    } do
      # The tasks are the real ones. Only their programs are false, and they need no tool.
      write!(root, "mise.toml", Regex.replace(~r/^\[tools\].*?(?=^\[)/ms, tasks(), ""))
      program!(root, "bin/docker", "exit 0")
      program!(root, "bin/mix", "exit 0")
      program!(root, "bin/gitleaks", "exit 0")

      program!(root, "scripts/test_part.sh", """
      echo "$1 $2" >> parts.log
      [ ! -e "fail.$1" ] || exit 3
      """)

      all = for part <- 1..parts(), do: "#{part} #{parts()}"

      for task <- ["verify", "checks:test"] do
        File.rm(Path.join(root, "parts.log"))
        assert {output, 0} = mise(root, task)
        assert Enum.sort(String.split(read(root, "parts.log"), "\n", trim: true)) == all, output
      end

      write!(root, "fail.#{parts()}", "")

      for task <- ["verify", "checks:test"] do
        assert {output, status} = mise(root, task)
        assert status != 0, output
      end
    end

    test "K32-AC8 a run uses no database and no port of Koba" do
      assert String.starts_with?(Koba.Repo.config()[:database], "koba_test")
      assert KobaWeb.Endpoint.config(:http)[:port] != 4150
    end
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

  defp tasks, do: File.read!("mise.toml")

  # The number of parts in the real mise.toml. Each part gives its number and this number.
  defp parts do
    found =
      for [_, part, parts] <-
            Regex.scan(~r/^run = "sh scripts\/test_part\.sh (\d+) (\d+)"$/m, tasks()),
          do: {String.to_integer(part), String.to_integer(parts)}

    assert found != []
    assert Enum.sort(found) == for(part <- 1..length(found), do: {part, length(found)})
    length(found)
  end

  defp files_of(root, part, parts) do
    script = ["scripts/test_parts.exs", to_string(part), to_string(parts)]
    assert {output, 0} = Command.run(["elixir" | script], cd: root)
    String.split(output, "\n", trim: true)
  end

  defp part(root, part, parts) do
    script = ["scripts/test_part.sh", to_string(part), to_string(parts)]
    Command.run(["sh" | script], cd: root, env: [{"PATH", path(root)}])
  end

  defp mise(root, task) do
    # No setting of this computer, and no variable of the run around this test.
    Command.run(["mise", "run", task],
      cd: root,
      env: [
        {"PATH", path(root)},
        {"MISE_TRUSTED_CONFIG_PATHS", "/"},
        {"MISE_GLOBAL_CONFIG_FILE", Path.join(root, "no-settings.toml")},
        {"MISE_YES", "1"}
      ]
    )
  end

  # This false Mix writes its database and its arguments. Only the tests get the status.
  defp mix!(root) do
    program!(root, "bin/mix", """
    echo "$KOBA_TEST_DATABASE $*" >> mix.log
    [ "$1" != test ] || [ ! -e status ] || exit "$(cat status)"
    """)
  end

  defp path(root), do: Path.join(root, "bin") <> ":" <> System.get_env("PATH")

  defp program!(root, name, text) do
    write!(root, name, "#!/bin/sh\n" <> text <> "\n")
    File.chmod!(Path.join(root, name), 0o755)
  end

  defp write!(root, name, text) do
    path = Path.join(root, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
  end

  defp read(root, name), do: File.read!(Path.join(root, name))

  # A second Elixir, without mix and without a database.
  defp elixir(arguments, temporary) do
    code = Path.dirname(to_string(:code.which(Koba.GitFixture)))

    System.cmd("elixir", ["-pa", code | arguments],
      env: [{"TMPDIR", temporary}],
      stderr_to_stdout: true
    )
  end
end
