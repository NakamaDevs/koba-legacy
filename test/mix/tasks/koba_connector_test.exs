defmodule Mix.Tasks.Koba.ConnectorTest do
  @moduledoc """
  The real command in its own process, with an invented home folder and a server on a free port. See
  `docs/specs/k34-many-computers.md`.
  """
  use Koba.DataCase, async: false

  import Koba.ConnectorFixture

  alias Koba.{Computers, Connector}
  alias Koba.Computers.Connections

  setup {Koba.FolderFixture, :folder}

  # The command finds this false program before a real one.
  defp command!(computer, arguments) do
    bin = Path.join(computer.home, "bin")
    File.mkdir_p!(bin)
    File.cp!(computer.program, Path.join(bin, "rex"))

    environment = [
      {"HOME", computer.home},
      {"PATH", bin <> ":" <> System.get_env("PATH")},
      {"MIX_ENV", "test"},
      {"MIX_HOME", Mix.Utils.mix_home()},
      {"PORT", "1"},
      {"KOBA_SESSION_PREFIX", "test-"}
    ]

    port =
      Port.open({:spawn_executable, System.find_executable("mix")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["koba.connector" | arguments],
        env: for({name, value} <- environment, do: {to_charlist(name), to_charlist(value)})
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    # Only this process, which is one BEAM.
    on_exit(fn -> System.cmd("kill", ["-9", to_string(pid)], stderr_to_stdout: true) end)
    {port, to_string(pid)}
  end

  defp output(port, text \\ "") do
    receive do
      {^port, {:data, data}} -> output(port, text <> data)
      {^port, {:exit_status, status}} -> {text, status}
    after
      60_000 -> flunk("The command did not end: #{text}")
    end
  end

  defp processes, do: "ps" |> System.cmd(["-axww", "-o", "command="]) |> elem(0)

  # The open network connections of the process.
  defp network(pid) do
    {text, _status} = System.cmd("lsof", ["-nP", "-a", "-p", pid, "-i"], stderr_to_stdout: true)
    text |> String.split("\n", trim: true) |> Enum.drop(1)
  end

  test "K34-AC2 K34-AC10 K34-AC13 the commands add the computer, and open nothing", context do
    port = koba!()
    one = computer!(context.tmp_dir, "one", port)
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())

    {add, _pid} = command!(one, ["--add"])
    Port.command(add, code.text <> "\n")
    assert {text, 0} = output(add)
    assert text =~ "This computer is added"
    refute text =~ code.text
    key = key(one)
    id = Computers.by_key(key)
    assert id

    {work, pid} = command!(one, [])
    wait(fn -> id in Connections.list() and Computers.get(id).state end, 3_000)

    assert [connection] = network(pid)
    assert connection =~ "->127.0.0.1:#{port} (ESTABLISHED)"
    {arguments, 0} = System.cmd("ps", ["-ww", "-o", "command=", "-p", pid])
    assert arguments =~ "koba.connector"
    refute arguments =~ ~r/-s?name\b/
    all = processes()
    for secret <- [key, code.text], do: refute(all =~ secret)

    assert %{rex: "works", clones: [%{"folder" => "work/one"}]} = Computers.get(id).state
    assert File.read!(Path.join(one.home, "starts")) == "server status --autostart=false\n"

    Computers.remove(id)
    assert {text, 1} = output(work)
    assert text =~ "The server does not know this computer"
    refute text =~ key
  end

  test "K34-AC2 Ctrl+C at the question adds nothing, and the code still works", context do
    one = computer!(context.tmp_dir, "one", koba!())
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())

    {add, _pid} = command!(one, ["--add"])
    Port.command(add, code.text <> <<3>>)
    assert {text, 1} = output(add)
    assert text =~ "No computer is added"
    refute text =~ code.text
    assert Computers.list() == []
    assert File.ls!(Path.join(one.home, ".koba")) == ["connector.json"]
    assert Connector.add(code.text, options(one)) == :ok
  end

  describe "#73 the text before the question for the code" do
    @shows "This terminal cannot hide the text, so it SHOWS the code while you type it."
    @hides "The code of the page Computers (the terminal does not show it):"

    test "without TERM, the command says that the terminal shows the code" do
      for term <- [nil, ""] do
        text = Mix.Tasks.Koba.Connector.question(true, :ok, term)
        assert text =~ @shows
        assert String.ends_with?(text, "The code of the page Computers:")
      end
    end

    test "with TERM=dumb, the command says that the terminal shows the code" do
      text = Mix.Tasks.Koba.Connector.question(true, :ok, "dumb")
      assert text =~ @shows
      assert text =~ "clear it afterward"
      refute text =~ "does not show it"
    end

    test "with TERM=xterm-256color, the command says that the terminal hides the code" do
      assert Mix.Tasks.Koba.Connector.question(true, :ok, "xterm-256color") == @hides
    end

    test "a terminal that refuses the raw mode shows the code, with each TERM" do
      for term <- [nil, "dumb", "xterm-256color"],
          mode <- [{:error, :already_started}, {:error, :enotsup}] do
        assert Mix.Tasks.Koba.Connector.question(true, mode, term) =~ @shows
      end
    end

    test "without a terminal, the command gives no warning, with each TERM" do
      for term <- [nil, "dumb", "xterm-256color"] do
        assert Mix.Tasks.Koba.Connector.question(false, :no_terminal, term) ==
                 "The code of the page Computers:"
      end
    end
  end

  test "K34-AC10 a code is not an option, and the error does not repeat it" do
    for arguments <- [["--add", "ABCD-EFGH"], ["--code", "ABCD-EFGH"], ["ABCD-EFGH"]] do
      error = assert_raise Mix.Error, fn -> Mix.Tasks.Koba.Connector.run(arguments) end
      refute error.message =~ "ABCD"
    end
  end
end
