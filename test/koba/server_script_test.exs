defmodule Koba.ServerScriptTest do
  @moduledoc "How Koba ends and starts again. See `docs/specs/k46-stay-up-on-a-busy-computer.md`."
  use ExUnit.Case, async: true

  setup do
    root = Path.join(System.tmp_dir!(), "koba-script-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)
    %{root: root}
  end

  defp program(root, name, text) do
    path = Path.join(root, name)
    File.write!(path, "#!/bin/sh\n" <> text)
    File.chmod!(path, 0o755)
  end

  defp server(root, more \\ []) do
    environment =
      Map.merge(
        %{
          "PATH" => root <> ":" <> System.get_env("PATH"),
          "KOBA_RESTART_WAIT" => "0",
          "OSHABERI_API_TOKEN" => nil
        },
        Map.new(more)
      )

    System.cmd("sh", ["scripts/server.sh"], env: environment, stderr_to_stdout: true)
  end

  defp starts(root),
    do: root |> Path.join("log") |> File.read!() |> String.split("\n", trim: true)

  test "K46-AC7 Koba starts again after an error, and the script asks 1Password one time", %{
    root: root
  } do
    program(root, "op", ~s(echo x >> "#{root}/op.log"; echo synthetic))

    program(root, "mix", """
    [ "$1" = phx.server ] || exit 0
    echo "$OSHABERI_API_TOKEN $ERL_CRASH_DUMP_SECONDS" >> "#{root}/log"
    [ $(wc -l < "#{root}/log") -ge 3 ] || exit 1
    """)

    {text, status} = server(root, [{"OSHABERI_API_TOKEN", "op://vault/item/field"}])
    assert status == 0
    assert starts(root) == List.duplicate("synthetic 0", 3)
    assert File.read!(Path.join(root, "op.log")) == "x\n"
    assert text =~ "It starts again in 0 seconds (2 of 5)."
    refute text =~ "synthetic"
  end

  test "K46-AC7 it stops after 5 new starts, and a long work starts the count again", %{
    root: root
  } do
    program(root, "mix", ~s([ "$1" = phx.server ] || exit 0; echo x >> "#{root}/log"; exit 7))
    {text, status} = server(root)
    assert status == 7
    assert length(starts(root)) == 6
    assert text =~ "this script stops now"

    File.rm!(Path.join(root, "log"))

    program(root, "mix", """
    [ "$1" = phx.server ] || exit 0
    echo x >> "#{root}/log"
    [ $(wc -l < "#{root}/log") -ge 9 ] || exit 7
    """)

    assert {_, 0} = server(root, [{"KOBA_RESTART_LONG", "0"}])
    assert length(starts(root)) == 9
  end

  test "K46-AC7 a stop by a person starts nothing", %{root: root} do
    program(root, "mix", """
    [ "$1" = phx.server ] || exit 0
    trap 'echo stopped >> "#{root}/log"; exit 1' TERM
    echo "$PPID" > "#{root}/script"
    echo x >> "#{root}/log"
    while :; do sleep 0.05; done
    """)

    task = Task.async(fn -> server(root) end)
    Koba.AgentFixture.wait_until(fn -> File.exists?(Path.join(root, "log")) end)
    script = root |> Path.join("script") |> File.read!() |> String.trim()
    System.cmd("kill", ["-TERM", script])
    assert {_, 1} = Task.await(task, 20_000)
    assert starts(root) == ["x", "stopped"]
  end

  test "K46-AC6 the end of the application ends the process with an error status" do
    # Tests must not end like this, and the other environments must.
    text = File.read!("mix.exs")
    assert text =~ "start_permanent: Mix.env() != :test"

    code = """
    defmodule Part do
      use Application
      def start(_, _), do: Supervisor.start_link([], strategy: :one_for_one, name: Part.Top)
    end
    :ok = :application.load({:application, :part, [vsn: ~c"1", modules: [], registered: [],
      applications: [:kernel, :stdlib], mod: {Part, []}]})
    {:ok, _} = Application.ensure_all_started(:part, :permanent)
    spawn(fn -> Process.exit(Process.whereis(Part.Top), :kill) end)
    Process.sleep(20_000)
    System.halt(0)
    """

    env = [{"ERL_CRASH_DUMP_SECONDS", "0"}]
    {_, status} = System.cmd("elixir", ["-e", code], env: env, stderr_to_stdout: true)
    assert status != 0
  end
end
