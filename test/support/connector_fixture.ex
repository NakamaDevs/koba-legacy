defmodule Koba.ConnectorFixture do
  @moduledoc """
  Invented computers for the tests of `docs/specs/k34-many-computers.md`. Each one has its own home
  folder, a false program in place of the Rex command, and invented clones. Nothing here uses port 4150
  or `~/.koba`.
  """
  import ExUnit.Assertions
  import ExUnit.Callbacks
  import Koba.GitFixture

  alias Koba.{Computers, Connector}
  alias Koba.Computers.Connections

  # The answer to a sign of life has its normal time. With a short one, a busy computer ends a good
  # connection, and the new one makes a read that the test did not ask for.
  @fast %{waits: [50, 100], beat: 150}

  @doc "A server on a free port, with the process that knows the connections."
  def koba! do
    start_supervised!(Connections)
    Koba.ApiFixture.server!()
  end

  @doc "The home folder of a computer with one clone, `work/NAME`, and a file for this server."
  def computer!(root, name, port, status \\ 0) do
    home = Path.join(root, name)
    clone = repository!(Path.join(home, "projects/#{name}"), "git@github.com:Example/#{name}.git")
    File.mkdir_p!(Path.join(home, ".koba"))
    File.chmod!(Path.join(home, ".koba"), 0o700)
    program = Path.join(home, "false-program")
    File.write!(program, "#!/bin/sh\necho \"$@\" >> #{home}/starts\nexit #{status}\n")
    File.chmod!(program, 0o755)
    computer = %{name: name, home: home, clone: clone, program: program, file: file(home)}
    settings!(computer, port)
    computer
  end

  defp file(home), do: Path.join(home, ".koba/connector.json")

  def settings!(computer, port, folders \\ [%{name: "work", path: "~/projects"}]) do
    server = if is_integer(port), do: "http://127.0.0.1:#{port}", else: port
    # In one step: a read of the connector that works now must not see an empty or a half file.
    File.write!(computer.file <> ".new", Jason.encode!(%{server: server, folders: folders}))
    File.rename!(computer.file <> ".new", computer.file)
  end

  def options(computer, more \\ []),
    do: Keyword.merge([home: computer.home, program: computer.program, times: @fast], more)

  @doc "Adds the computer with a code of the server. Gives its identifier."
  def add!(computer) do
    {:ok, code} = Computers.new_code(computer.name, DateTime.utc_now())
    assert Connector.add(code.text, options(computer)) == :ok
    Computers.by_key(key(computer))
  end

  def key(computer),
    do: computer.home |> Path.join(".koba/connector-key") |> File.read!() |> String.trim()

  @doc "Starts the connector, and waits for its first state."
  def connect!(computer, id, more \\ []) do
    connector = start!(computer, more)
    wait(fn -> id in Connections.list() and Computers.get(id).state end)
    connector
  end

  def start!(computer, more \\ []),
    do: start_supervised!({Connector, options(computer, more)}, id: make_ref())

  @doc "Waits until the function gives a value, for at most 10 seconds."
  def wait(function, left \\ 500) do
    cond do
      value = function.() -> value
      left == 0 -> flunk("Nothing changed in 10 seconds")
      true -> Process.sleep(20) && wait(function, left - 1)
    end
  end

  @doc """
  A small network between a computer and this port. `stall/1` stops it without a close, and
  `flow/1` starts it again for new connections. `cut/2` closes the first connection that has this text
  for the computer. Gives its port and its process.
  """
  def network!(port) do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, own} = :inet.port(listener)
    {:ok, state} = Agent.start_link(fn -> :flow end)
    pid = spawn_link(fn -> accept(listener, port, state) end)
    :ok = :gen_tcp.controlling_process(listener, pid)
    {own, state}
  end

  def stall(network), do: Agent.update(network, fn _ -> :stall end)
  def flow(network), do: Agent.update(network, fn _ -> :flow end)
  def cut(network, text), do: Agent.update(network, fn _ -> {:cut, text} end)
  def drop_reply(network, text), do: Agent.update(network, fn _ -> {:drop, text} end)

  defp accept(listener, port, network) do
    {:ok, socket} = :gen_tcp.accept(listener)

    pid =
      spawn(fn ->
        receive do: (:start -> :ok)
        # A connection that starts without a network gets no answer, also later.
        if Agent.get(network, & &1) == :stall, do: Process.sleep(:infinity)
        {:ok, other} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: true])
        :inet.setopts(socket, active: true)
        copy(socket, other, network)
      end)

    :gen_tcp.controlling_process(socket, pid)
    send(pid, :start)
    accept(listener, port, network)
  end

  # The sockets of the process close with it.
  defp cut!(network) do
    Agent.update(network, fn _ -> :was_cut end)
    :normal
  end

  defp copy(one, two, network) do
    receive do
      {:tcp, from, data} ->
        case Agent.get(network, & &1) do
          :stall ->
            Process.sleep(:infinity)

          {:cut, text} when from == two ->
            if data =~ text, do: exit(cut!(network)), else: :gen_tcp.send(one, data)

          {:drop, text} when from == two ->
            if data =~ text,
              do: Agent.update(network, fn _ -> :dropped end),
              else: :gen_tcp.send(one, data)

          _ ->
            :gen_tcp.send(if(from == one, do: two, else: one), data)
        end

        copy(one, two, network)

      {:tcp_closed, _} ->
        :ok
    end
  end
end
