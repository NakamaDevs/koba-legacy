defmodule Koba.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Koba.ServerMode

  @build Application.compile_env!(:koba, :build)

  # The settings come first, so a wrong one opens no port.
  @impl true
  def start(_type, _args) do
    with {:ok, settings} <- ServerMode.read(System.get_env(), @build) do
      if settings, do: Application.put_env(:koba, :server_mode, settings)

      children =
        if settings,
          do: server(),
          # Tests start their own Jido instance, because each one needs a sandbox connection.
          else: children(Application.get_env(:koba, :start_jido, true))

      # See https://elixir.hexdocs.pm/Supervisor.html
      # for other strategies and supported options
      opts = [strategy: :one_for_one, name: Koba.Supervisor]
      Supervisor.start_link(children, opts)
    end
  end

  @doc """
  The processes on a server, in start order. It only reads GitHub and Linear, so it has no tasks, agents,
  clean-up, catalog, or sessions, and no key of the API. See `docs/specs/k36-sign-in-to-the-server.md`.
  """
  def server do
    [
      KobaWeb.Telemetry,
      TwMerge.Cache,
      Koba.Repo,
      Koba.Jido,
      {DNSCluster, query: Application.get_env(:koba, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Koba.PubSub},
      Koba.Computers.Connections,
      # The end of a session waits here, so it is there before the first request.
      {Task.Supervisor, name: Koba.Work.Programs},
      KobaWeb.Endpoint,
      Koba.Observer.Poller,
      Koba.Pulls.Poller,
      Koba.Workspace.Poller
    ]
  end

  @doc """
  The processes in start order. `Koba.Alone` stops a second Koba before it can write. Jido reads its agents through the repo, and the key of the API is there
  before the first request, and so is the process that knows the connected computers. A test has no Jido here, and makes no key in the home folder of the owner.
  """
  def children(start_jido?) do
    [KobaWeb.Telemetry, TwMerge.Cache, Koba.Repo] ++
      if(start_jido?, do: [Koba.Alone, Koba.Jido], else: []) ++
      [
        {DNSCluster, query: Application.get_env(:koba, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Koba.PubSub}
      ] ++
      if(start_jido?, do: [Koba.Api.Key, Koba.Computers.Connections], else: []) ++
      [KobaWeb.Endpoint] ++
      if(start_jido?,
        do: [
          # A review can be due at once, and its model needs this process.
          {Task.Supervisor, name: Koba.Work.Programs},
          Koba.Tasks.Supervisor,
          Koba.Tasks.Watcher,
          Koba.Work.Server,
          Koba.Observer.Once,
          Koba.Observer.Poller,
          Koba.Cleanup.Poller,
          Koba.Pulls.Poller,
          Koba.Tasks.CatalogPoller,
          Koba.Sessions.Readers,
          Koba.Sessions.Poller,
          Koba.Workspace.Poller
        ],
        else: []
      )
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    KobaWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
