defmodule Koba.ProgramStartTest do
  @moduledoc "One module starts each program, and it refuses this on a server."
  use ExUnit.Case, async: false

  alias Koba.{Command, Program, ServerMode}

  @starts [
    {[:System], :cmd},
    {[:System], :shell},
    {[:Port], :open},
    {:os, :cmd},
    {:erlang, :open_port}
  ]

  # Each place in the text that can start a program.
  defp starts(code, file) do
    {_, found} =
      code
      |> Code.string_to_quoted!(file: file)
      |> Macro.prewalk([], fn
        {{:., _, [{:__aliases__, _, module}, name]}, meta, _} = node, found ->
          {node, if({module, name} in @starts, do: [meta[:line] | found], else: found)}

        {{:., _, [module, name]}, meta, _} = node, found when is_atom(module) ->
          {node, if({module, name} in @starts, do: [meta[:line] | found], else: found)}

        # With an import, another name, or `apply`, the call would not have the name of the module.
        {kind, meta, [{:__aliases__, _, module} | _]} = node, found
        when kind in [:import, :alias, :apply] and module in [[:System], [:Port]] ->
          {node, [meta[:line] | found]}

        node, found ->
          {node, found}
      end)

    found
  end

  test "K36-AC16 the test finds a place that can start a program" do
    for code <- [
          "System.cmd(\"a\", [])",
          "a |> System.shell()",
          "&System.cmd/2",
          "Port.open({:spawn, \"a\"}, [])",
          ":os.cmd(~c\"a\")",
          ":erlang.open_port(a, [])",
          "import System",
          "alias Port, as: P",
          "apply(System, :cmd, [])"
        ],
        do: assert(starts(code, "a") == [1], code)

    assert starts("System.get_env()", "a") == []
  end

  test "K36-AC16 only Koba.Program starts a program" do
    files = Path.wildcard("lib/**/*.ex")
    assert length(files) > 100

    found = for file <- files, starts(File.read!(file), file) != [], do: file
    assert found == ["lib/koba/program.ex"]
  end

  test "K36-AC16 a server starts no program" do
    file = Path.join(System.tmp_dir!(), "k36-#{System.unique_integer([:positive])}")
    assert {"", 0} = Program.cmd("true", [])
    Application.put_env(:koba, :server_mode, Koba.ServerFixture.settings())
    on_exit(fn -> Application.delete_env(:koba, :server_mode) end)

    assert_raise RuntimeError, ServerMode.text(), fn -> Program.cmd("touch", [file]) end

    assert_raise RuntimeError, ServerMode.text(), fn ->
      Program.open({:spawn_executable, "/usr/bin/touch"}, args: [file])
    end

    assert Command.run(["touch", file]) == {ServerMode.text(), 126}
    refute File.exists?(file)
  end

  test "K36-AC16 a server without a token gives a text, and asks nobody" do
    before = System.get_env("GITHUB_TOKEN")
    System.delete_env("GITHUB_TOKEN")
    on_exit(fn -> if before, do: System.put_env("GITHUB_TOKEN", before) end)
    Koba.ServerFixture.server!()

    for read <- [
          &Koba.GitHub.Client.read/1,
          &Koba.GitHub.Client.repositories/1,
          &Koba.GitHub.Client.statuses/1
        ] do
      assert {:error, "This server has no GITHUB_TOKEN" <> _} = read.("example/repo")
    end
  end
end
