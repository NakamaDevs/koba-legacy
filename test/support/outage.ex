defmodule Koba.Outage do
  @moduledoc """
  A second Erlang process with the agents of Koba, its own database, and a proxy between them. The proxy
  can stop, and then the database gives no answer, as on a computer with too much work.
  """

  import ExUnit.Callbacks

  alias Ecto.Adapters.Postgres
  alias Koba.Repo

  @doc """
  Starts all. The options are for the tests of a start: `up?: false` starts without the database, and `koba`
  says what starts. `:parts` is without `Koba.Alone`, `:own` is with it and does not wait for the end of the
  start, and `:server` has the parts of a server.
  """
  def start!(options \\ []) do
    config = Repo.config()
    name = "koba_test_outage_#{System.pid()}_#{System.unique_integer([:positive])}"

    direct =
      Keyword.merge(config, database: name, pool: DBConnection.ConnectionPool, pool_size: 2)

    :ok = Postgres.storage_up(direct)
    on_exit(fn -> :ok = Postgres.storage_down(Keyword.put(direct, :force_drop, true)) end)

    proxy = proxy!(config[:port])

    through =
      Keyword.merge(direct,
        port: proxy.port,
        pool_size: 5,
        timeout: 300,
        connect_timeout: 300,
        handshake_timeout: 300,
        queue_target: 50,
        queue_interval: 100,
        backoff_min: 50,
        backoff_max: 200
      )

    {:ok, peer, _node} =
      :peer.start_link(%{connection: :standard_io, wait_boot: 60_000, args: [~c"+S", ~c"2:2"]})

    call(peer, :code, :add_paths, [:code.get_path()])

    settings =
      :koba
      |> Application.get_all_env()
      |> Keyword.merge([{Repo, through}, {:database_waits, {50, 400}}])

    call(peer, __MODULE__, :prepare, [settings])
    call(peer, __MODULE__, :migrate, [direct])
    outage = %{peer: peer, proxy: proxy}
    if options[:up?] == false, do: stop(outage)
    koba = options[:koba] || :parts

    if koba == :own,
      do: call(peer, :erlang, :spawn, [__MODULE__, :boot, [koba]]),
      else: call(peer, __MODULE__, :boot, [koba])

    outage
  end

  def call(%{peer: peer}, module, name, arguments), do: call(peer, module, name, arguments)
  def call(peer, module, name, arguments), do: :peer.call(peer, module, name, arguments, 60_000)

  @doc "The database gives no answer from now on. The connections stay open."
  def stop(%{proxy: proxy}), do: :ets.insert(proxy.table, {:open?, false})

  @doc "The database answers again. The old connections close."
  def back(%{proxy: proxy}) do
    :ets.insert(proxy.table, {:open?, true})
    for {{:socket, socket}} <- sockets(proxy), do: close(proxy, socket)
    :ok
  end

  defp sockets(proxy), do: :ets.match_object(proxy.table, {{:socket, :_}})

  defp close(proxy, socket) do
    :ets.delete(proxy.table, {:socket, socket})
    :gen_tcp.close(socket)
  end

  ## In the other process

  def prepare(settings) do
    {:ok, _} = Application.ensure_all_started(:elixir)
    Application.put_env(:logger, :level, :error)

    for name <- ~w(logger ecto_sql postgrex phoenix_pubsub jason jido)a,
        do: {:ok, _} = Application.ensure_all_started(name)

    :ok = Application.load(:koba)
    for {key, value} <- settings, do: Application.put_env(:koba, key, value)
    Logger.configure(level: :none)
  end

  def migrate(config) do
    {:ok, pid} = Repo.start_link(config)
    Ecto.Migrator.run(Repo, :up, all: true, log: false)
    Supervisor.stop(pid)
  end

  @doc "The same specifications as in the real Koba, below a supervisor with the same limits."
  def boot(koba) do
    needed = [
      Repo,
      Koba.Jido,
      Koba.PubSub,
      Koba.Work.Programs,
      Koba.Tasks.Supervisor,
      Koba.Work.Server
    ]

    needed = if koba == :own, do: [Koba.Alone | needed], else: needed
    all = if koba == :server, do: Koba.Application.server(), else: Koba.Application.children(true)

    children =
      for child <- all,
          spec = Supervisor.child_spec(child, []),
          spec.id in needed or match?({Phoenix.PubSub, _}, child),
          do: spec

    {:ok, pid} = Supervisor.start_link(children, strategy: :one_for_one, name: Koba.Supervisor)
    # The process of this call ends now.
    Process.unlink(pid)
    :ok
  end

  ## The proxy

  defp proxy!(target) do
    options = [:binary, active: true, reuseaddr: true, ip: {127, 0, 0, 1}]
    {:ok, listen} = :gen_tcp.listen(0, options)
    {:ok, port} = :inet.port(listen)
    test = self()

    # The table and all connections end with this process.
    accept = fn ->
      table = :ets.new(:proxy, [:public])
      :ets.insert(table, {:open?, true})
      send(test, {:proxy, table})
      accept(listen, table, target)
    end

    start_supervised!(%{id: :proxy, start: {Task, :start_link, [accept]}})
    receive do: ({:proxy, table} -> %{port: port, table: table})
  end

  defp accept(listen, table, target) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        pid = spawn_link(fn -> receive(do: (:go -> connect(socket, table, target))) end)
        :ok = :gen_tcp.controlling_process(socket, pid)
        send(pid, :go)
        accept(listen, table, target)

      {:error, _} ->
        :ok
    end
  end

  defp connect(socket, table, target) do
    :ets.insert(table, {{:socket, socket}})
    {:ok, server} = :gen_tcp.connect({127, 0, 0, 1}, target, [:binary, active: true])
    pump(socket, server, table)
  end

  defp pump(socket, server, table) do
    receive do
      {:tcp, from, data} ->
        # Without an answer, the text is lost, and the connection closes later.
        if :ets.lookup(table, :open?) == [open?: true],
          do: :gen_tcp.send(if(from == socket, do: server, else: socket), data)

        pump(socket, server, table)

      {:tcp_error, _, _} ->
        pump(socket, server, table)

      {:tcp_closed, _} ->
        :gen_tcp.close(socket)
        :gen_tcp.close(server)
    end
  end
end
