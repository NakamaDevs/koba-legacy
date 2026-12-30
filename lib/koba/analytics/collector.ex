defmodule Koba.Analytics.Collector do
  @moduledoc """
  Copy timing fields into one local DuckDB file. See K68.
  A restart replays the operational records. Later reads include new, open and recently finished attempts.
  A failed sample leaves work and the last good summary available.
  """
  use GenServer
  import Ecto.Query
  alias Koba.{Analytics, Repo, Work, Workspace}
  alias Koba.Work.{Attempt, Run}

  @topic "delivery:analytics"
  @retry 30_000
  @reconcile 300_000

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  @doc "Read the last sample without waiting for DuckDB."
  def snapshot do
    GenServer.call(__MODULE__, :snapshot, 50)
  catch
    :exit, _ -> :unavailable
  end

  @doc "The file and the workspace of this collector, for an import. Nil when the collector does not answer."
  def place do
    GenServer.call(__MODULE__, :place, 1_000)
  catch
    :exit, _ -> nil
  end

  @doc "Asks for a new sample soon, for example after an import."
  def refresh, do: GenServer.cast(__MODULE__, :refresh)

  @doc "Record the time that the run left the queue. Never wait for a file or send a prompt."
  def admitted(_run, _attempt, nil), do: :ok

  def admitted(%Run{id: id}, %Attempt{run_id: id, id: attempt}, %DateTime{} = queued) do
    GenServer.cast(__MODULE__, {:admitted, attempt, queued})
  end

  @impl true
  def init(options) do
    Work.subscribe()
    {config, workspace, legacy} = settings(options)
    Process.send_after(self(), :reconcile, @reconcile)

    {:ok,
     schedule(
       %{
         config: config,
         workspace: workspace,
         # The name that the rows of an older file have. Nil when it is the workspace ID.
         legacy: legacy,
         cache: :loading,
         task: nil,
         timer: nil,
         pending: false,
         since: nil,
         queue: %{},
         batch: Keyword.get(options, :batch, 200),
         # The health pages that the projects name, and the program that reads one. See `Koba.Analytics.Health`.
         health: Keyword.get(options, :health, &Analytics.Health.targets/0),
         reader: Keyword.get(options, :reader, &Analytics.Health.read/1),
         health_at: nil,
         interval: Keyword.get(options, :interval, 5_000)
       },
       0
     )}
  end

  @impl true
  def handle_call(:snapshot, _from, state), do: {:reply, state.cache, state}

  def handle_call(:place, _from, state),
    do: {:reply, %{config: state.config, workspace: state.workspace}, state}

  @impl true
  def handle_cast({:admitted, id, queued}, state) do
    queue =
      if map_size(state.queue) < 500, do: Map.put(state.queue, id, queued), else: state.queue

    {:noreply, schedule(%{state | queue: queue}, state.interval)}
  end

  def handle_cast(:refresh, state), do: {:noreply, schedule(state, 0)}

  @impl true
  def handle_info(:work_changed, state), do: {:noreply, schedule(state, state.interval)}

  def handle_info(:reconcile, state) do
    Process.send_after(self(), :reconcile, @reconcile)
    {:noreply, schedule(state, 0)}
  end

  def handle_info(:refresh, state) do
    now = System.monotonic_time(:millisecond)
    due = is_nil(state.health_at) or now - state.health_at >= @reconcile

    args =
      state
      |> Map.take([:config, :workspace, :legacy, :batch, :queue, :since, :health, :reader])
      |> Map.put(:health_due, due)

    task = Task.Supervisor.async_nolink(Koba.Work.Programs, fn -> refresh(args) end)

    {:noreply,
     %{
       state
       | task: task,
         timer: nil,
         pending: false,
         health_at: if(due, do: now, else: state.health_at)
     }}
  end

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(%{state | task: nil}, result)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{task: %Task{ref: ref}} = state),
    do: {:noreply, finish(%{state | task: nil}, :unavailable)}

  defp schedule(%{task: %Task{}} = state, _delay), do: %{state | pending: true}

  defp schedule(%{timer: nil} = state, delay),
    do: %{state | timer: Process.send_after(self(), :refresh, delay)}

  defp schedule(state, _delay), do: state

  defp finish(state, {:ok, summary, since, seen}) do
    state = notify(%{state | since: since, queue: Map.drop(state.queue, seen)}, {:ready, summary})
    if state.pending, do: schedule(state, state.interval), else: state
  end

  defp finish(state, _) do
    cache =
      case state.cache do
        {_, data} -> {:stale, data}
        _ -> :unavailable
      end

    state |> Map.put(:since, nil) |> notify(cache) |> schedule(@retry)
  end

  defp notify(state, result) do
    Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :analytics_updated)
    %{state | cache: result}
  end

  # The file keeps the name that it had before #122, so an update of Koba uses the same file. The facts have
  # the workspace ID that the runs have. `legacy` is the name of the rows from before the change.
  defp settings(options) do
    named = Keyword.get(options, :workspace) || System.get_env("KOBA_ANALYTICS_WORKSPACE")

    key = named || file_key()
    id = named || workspace_id() || key

    config =
      Keyword.get_lazy(options, :config, fn ->
        base = Path.join(System.user_home!(), ".koba/analytics")
        file = Base.encode16(:crypto.hash(:sha256, key), case: :lower) <> ".duckdb"

        %{
          path: System.get_env("KOBA_ANALYTICS_FILE") || Path.join(base, file),
          executable: Analytics.executable(),
          timeout: 10_000
        }
      end)

    legacy = Keyword.get(options, :legacy, key)
    {config, id, if(legacy != id, do: legacy)}
  end

  defp file_key do
    root = [Path.expand(Workspace.config_path()), Repo.config()[:database]] |> Enum.join("|")
    "ws-" <> String.slice(Base.encode16(:crypto.hash(:sha256, root), case: :lower), 0, 24)
  end

  # The same ID as a run, a task and a notification have. Nil when the root has more than one workspace.
  defp workspace_id do
    case Application.get_env(:koba, :workspace) do
      "" <> root -> Koba.Workspaces.Identity.id(root)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp refresh(%{config: config, workspace: workspace} = args) do
    now = DateTime.utc_now(:second)

    with true <- is_binary(config.executable) and File.regular?(config.executable),
         true <- Path.type(config.path) == :absolute,
         :ok <- ensure_directory(Path.dirname(config.path)),
         :ok <- adopt(args),
         :ok <- copy(args, now, nil),
         {:ok, summary} <- Analytics.summary(config, %{workspace: workspace}) do
      repairs = Analytics.Budget.account(repairs(config, workspace))

      summary =
        Map.merge(summary, %{
          repairs: repairs,
          outcomes: Analytics.Budget.outcomes(repairs),
          health: Analytics.Health.sample(args, now)
        })

      {:ok, summary, DateTime.add(now, -30), Map.keys(args.queue)}
    else
      _ -> :unavailable
    end
  end

  defp repairs(config, workspace) do
    with {:ok, items} <- Analytics.Store.repairs(config, workspace) do
      linked = Analytics.Repairs.link(items)

      case for(%{status: "superseded", attempt: attempt} <- linked, do: attempt) do
        [] -> linked
        attempts -> replace(config, workspace, attempts, linked)
      end
    else
      _ -> :unavailable
    end
  end

  # A repair with a draft keeps its first comparison. Only the others can get a new source.
  defp replace(config, workspace, attempts, linked) do
    case Analytics.Store.repairs(config, workspace, attempts) do
      {:ok, items} -> Analytics.Repairs.link(items)
      _ -> linked
    end
  end

  # Only a full replay looks for rows with the old name: the start, and the sample after a failure.
  defp adopt(%{since: nil, legacy: "" <> legacy, config: config, workspace: workspace}) do
    with true <- File.regular?(config.path),
         {:ok, names} <- Analytics.Store.workspaces(config),
         true <- legacy in names do
      relink(config, legacy, workspace)
      Analytics.Store.rename(config, legacy, workspace)
    else
      _ -> :ok
    end
  end

  defp adopt(_args), do: :ok

  # The ID of a repair has the workspace in it. The draft of a repair keeps its link.
  defp relink(config, legacy, workspace) do
    with {:ok, repairs} <- Analytics.Store.repairs(config, legacy) do
      for %{repository: repository, origin: origin, step: step, id: old} <- repairs do
        new = Koba.Workflow.Projection.digest({workspace, repository, origin, step})

        Repo.update_all(from(l in "analytics_repair_items", where: l.repair_id == ^old),
          set: [repair_id: new]
        )
      end
    end
  end

  defp ensure_directory(dir) do
    if File.dir?(dir) do
      :ok
    else
      with :ok <- File.mkdir_p(dir), do: File.chmod(dir, 0o700)
    end
  end

  defp copy(args, now, cursor) do
    rows = attempts(args, cursor)

    facts =
      Enum.map(rows, fn row ->
        Map.merge(row, %{
          workspace: row.workspace || args.workspace,
          observed_at: now,
          queued_at: args.queue[row.attempt]
        })
      end)

    moved = Enum.filter(facts, &(&1.workspace != args.workspace))

    with :ok <- Analytics.Store.move(args.config, args.workspace, moved),
         :ok <- Analytics.collect(args.config, facts) do
      if length(rows) == args.batch, do: copy(args, now, List.last(rows).attempt), else: :ok
    end
  end

  defp attempts(%{since: since, queue: queue, batch: limit}, cursor) do
    query =
      from a in Attempt,
        join: r in Run,
        on: a.run_id == r.id,
        order_by: [asc: a.id],
        limit: ^limit,
        select: %{
          # The workspace of the run. A run from before #122 has none, and its fact gets the one of the root.
          workspace: coalesce(a.workspace_id, r.workspace_id),
          repository: r.repository,
          number: r.number,
          run: r.id,
          attempt: a.id,
          step: a.step,
          try: a.attempt,
          state: a.state,
          started_at: a.started_at,
          finished_at: a.finished_at,
          kind: a.kind,
          place: r.place,
          old: a.old,
          cost: a.cost,
          tokens: fragment("?->>'tokens'", a.proof),
          tokens_in: a.tokens_in,
          tokens_out: a.tokens_out,
          # A program writes the commit that it saw. A review writes the commit that it read. An agent writes
          # none, so its revision is the commit that the last program before it saw in the same run.
          commit:
            fragment(
              "coalesce(?->>'commit', ?->'review'->>'commit', (SELECT p.proof->>'commit' FROM work_attempts p WHERE p.run_id = ? AND p.position < ? AND p.proof->>'commit' IS NOT NULL ORDER BY p.position DESC LIMIT 1))",
              a.proof,
              a.proof,
              a.run_id,
              a.position
            ),
          cold: fragment("?->>'cold_start'", a.proof),
          programs: fragment("?->'programs'", a.proof),
          server: r.server,
          memory:
            fragment(
              "(SELECT max(s.memory) FROM work_workload_samples s WHERE s.attempt_id = ?)",
              a.id
            ),
          disk:
            fragment(
              "(SELECT max(s.disk) FROM work_workload_samples s WHERE s.attempt_id = ?)",
              a.id
            )
        }

    query =
      if since do
        where(
          query,
          [a, r],
          is_nil(a.finished_at) or a.started_at >= ^since or a.finished_at >= ^since or
            r.changed_at >= ^since or
            a.id in ^Map.keys(queue)
        )
      else
        query
      end

    query = if cursor, do: where(query, [a], a.id > ^cursor), else: query
    Enum.map(Repo.all(query), &measurement/1)
  end

  defp measurement(row) do
    origin =
      if not row.old and row.cold != "true" and row.kind in ["program", "claude"] and
           row.place in ["headless", "rex"],
         do: row.kind <> "/" <> row.place

    revision =
      if is_binary(row.commit) and row.commit =~ ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/,
        do: row.commit

    row
    |> Map.drop(
      ~w(kind place old commit cold cost programs server memory disk tokens_in tokens_out)a
    )
    |> Map.merge(%{
      origin: origin,
      revision: revision,
      cost_micros: micros(row.cost),
      tokens: tokens(row),
      peak_memory_mib: row.memory,
      peak_disk_mib: row.disk,
      test_seconds: test_seconds(row.programs),
      host_class: host_class(row.server)
    })
  end

  # Only a program that ran checks has a test duration. An attempt without one has no value, and not 0.
  defp test_seconds(programs) when is_list(programs) do
    case for(
           %{"checks" => [_ | _], "seconds" => seconds} <- programs,
           is_integer(seconds) and seconds >= 0,
           do: seconds
         ) do
      [] -> nil
      seconds -> Enum.sum(seconds)
    end
  end

  defp test_seconds(_programs), do: nil

  # The kind of computer, and never its name. Koba knows the system of this computer only.
  defp host_class(nil) do
    {_family, name} = :os.type()
    "local/" <> Atom.to_string(name)
  end

  defp host_class(_server), do: "rex"

  # An attempt with no cost has 0.0, which also says "not known" for a program. So 0 is not a sample.
  defp micros(cost) when is_number(cost) and cost > 0, do: round(cost * 1_000_000)
  defp micros(_cost), do: nil

  # An agent reports the tokens in and the tokens out, and the attempt keeps them. The proof of an attempt
  # has tokens only when its program wrote them. An attempt without a number has no value, and not 0.
  defp tokens(%{tokens_in: nil, tokens_out: nil, tokens: text}), do: whole(text)
  defp tokens(%{tokens_in: read, tokens_out: written}), do: (read || 0) + (written || 0)

  defp whole(text) when is_binary(text) do
    case Integer.parse(text) do
      {number, ""} when number >= 0 -> number
      _ -> nil
    end
  end

  defp whole(_other), do: nil
end
