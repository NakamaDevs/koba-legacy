defmodule Koba.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Koba.{Keeper, ServerMode}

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
      jido(),
      {DNSCluster, query: Application.get_env(:koba, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Koba.PubSub},
      # The limit of the wrong tries of a sign-in (#57).
      Koba.Accounts.Limit,
      Koba.Computers.Connections,
      # The end of a session waits here, so it is there before the first request.
      {Task.Supervisor, name: Koba.Work.Programs},
      KobaWeb.Endpoint,
      {Keeper, Koba.Service},
      {Keeper, Koba.Observer.One},
      {Keeper, Koba.Observer.Poller},
      {Keeper, Koba.Pulls.Poller},
      {Keeper, Koba.Workspace.Poller}
    ]
  end

  # Jido asks the database at its start, and without an answer it ends. That must not end Koba.
  defp jido, do: {Keeper, {Koba.Jido, 1_000, 10_000}}

  @doc """
  The processes in start order. `Koba.Alone` stops a second Koba before it can write. Jido reads its agents
  through the repo, and the key of the API is there
  before the first request, and so is the process that knows the connected computers. A test has no Jido here, and makes no key in the home folder of the owner.

  A `Koba.Keeper` holds each part that the pages do not need, so an error of this part never ends Koba.
  """
  def children(start_jido?) do
    [KobaWeb.Telemetry, TwMerge.Cache, Koba.Repo] ++
      if(start_jido?, do: [Koba.Alone, jido()], else: []) ++
      [
        {DNSCluster, query: Application.get_env(:koba, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Koba.PubSub},
        Koba.Accounts.Limit
      ] ++
      Koba.Simulator.children() ++
      if(start_jido?,
        do: [Koba.Api.Key, Koba.Computers.Connections, {Keeper, Koba.Tickets.Activity}],
        else: []
      ) ++
      [KobaWeb.Endpoint] ++
      if(start_jido?,
        do: [
          # A review can be due at once, and its model needs this process.
          {Task.Supervisor, name: Koba.Work.Programs},
          {Keeper, Koba.Work.Sampler},
          {Keeper, Koba.Work.PageTimes},
          {Keeper, Koba.Analytics.Collector},
          # The checks of step 9 work here, and a stopped workflow goes on with the same worker (#140).
          {Keeper, Koba.Workflow.CheckPool},
          {Keeper, {Koba.Workflow.Continuation, workers: [Koba.Workflow.CheckWorker]}},
          {Keeper, Koba.Tasks.Supervisor},
          {Keeper, Koba.Tasks.Watcher},
          # Before the server of the work, so the record of this start is there for its reconciliation.
          {Keeper, Koba.Service},
          {Keeper, Koba.Work.Server},
          {Keeper, Koba.Work.QueueServer},
          # A server has no queue, so it has no release task.
          {Keeper, Koba.Releases.Server},
          {Keeper, Koba.Notices.Keeper},
          # The writes to a tracker and the pushes that wait for their destination.
          {Keeper, Koba.Outbox.Sender},
          # The recurring reads of the sources of the inbox (#143).
          {Keeper, Koba.Inbox.Poller},
          {Keeper, Koba.Observer.One},
          {Keeper, Koba.Observer.Poller},
          {Keeper, Koba.Cleanup.Poller},
          {Keeper, Koba.Pulls.Poller},
          # The releases of the repositories, and what Koba sees at their destinations.
          {Keeper, Koba.ReleaseHistory.Poller},
          {Keeper, Koba.Delivery.Recheck},
          {Keeper, Koba.Demo.Watcher},
          {Keeper, Koba.Tasks.CatalogPoller},
          # The files of the projects, and the sources of the page Security.
          {Keeper, Koba.Projects.Poller},
          {Keeper, Koba.Sessions.Readers},
          {Keeper, Koba.Sessions.Poller},
          {Keeper, Koba.Workspace.Poller}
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
