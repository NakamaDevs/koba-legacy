defmodule Koba.Workflow.Continuation do
  @moduledoc """
  Resume only an explicit local run. A saved plan needs a separate request to run.
  The durable index holds keys and limits. The workflow remains the source of the scope.
  """

  use GenServer
  alias Koba.{LocalJournal, ServerMode, Workflow}
  alias Koba.Workflow.{Observation, Projection, SDLC}

  @index "workflow-continuation"
  @limit 3
  @delay 30_000
  @batch 4

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(options) do
    if ServerMode.on?() do
      :ignore
    else
      send(self(), :restore_checks)
      send(self(), :wake)

      {:ok,
       %{
         delay: Keyword.get(options, :delay_ms, @delay),
         workers: Map.new(Keyword.get(options, :workers, []), &{"worker:" <> inspect(&1), &1}),
         clock: Keyword.get(options, :clock, &DateTime.utc_now/0)
       }}
    end
  end

  @impl true
  def handle_info(:restore_checks, state) do
    Observation.recover()
    {:noreply, state}
  end

  def handle_info(:wake, state) do
    count =
      case LocalJournal.read(:pilot, @index) do
        {:ok, index} -> resume(index, state)
        _ -> 0
      end

    :telemetry.execute([:koba, :workflow, :resumed], %{count: count}, %{})
    Process.send_after(self(), :wake, @delay)
    {:noreply, state}
  end

  def track(snapshot, kind, work) do
    id = snapshot["id"]
    key = scope(snapshot, kind)

    request = %{
      "key" => key,
      "kind" => kind,
      "attempts" => 0,
      "at" => System.system_time(:millisecond)
    }

    with {:ok, index} <-
           change(fn index ->
             case index[id] do
               %{"key" => ^key} -> index
               _ -> Map.put(index, id, request)
             end
           end) do
      if index[id]["attempts"] >= @limit do
        {:error, :retry_limit}
      else
        result = work.()
        finish(id, key, result)
      end
    end
  end

  defp scope(snapshot, kind) do
    keys = Enum.map(snapshot["steps"], & &1["key"])
    Projection.digest({kind, snapshot["id"], snapshot["revision"], snapshot["issue"], keys})
  end

  defp change(fun), do: LocalJournal.update(:pilot, @index, fn index -> {:ok, fun.(index)} end)

  defp finish(_id, _key, {:error, reason} = result)
       when reason in [:unknown, :unavailable, :busy],
       do: result

  # A run with a wake time stays in the index. A new wait starts a new count.
  defp finish(id, key, {:ok, %{"wake_at" => wake}} = result) when is_binary(wake) do
    {:ok, time, _} = DateTime.from_iso8601(wake)
    update = %{"attempts" => 0, "wake" => DateTime.to_unix(time, :millisecond)}

    with {:ok, _} <-
           change(fn index ->
             if index[id]["key"] == key,
               do: Map.update!(index, id, &Map.merge(&1, update)),
               else: index
           end),
         do: result
  end

  defp finish(id, key, result) do
    with {:ok, _} <-
           change(fn index ->
             if index[id]["key"] == key, do: Map.delete(index, id), else: index
           end),
         do: result
  end

  defp resume(index, state) do
    now = DateTime.to_unix(state.clock.(), :millisecond)

    due =
      index
      |> Enum.filter(fn {_id, request} ->
        request["attempts"] < @limit and (request["wake"] || request["at"] + state.delay) <= now and
          runnable?(request["kind"], state.workers)
      end)
      |> Enum.sort_by(fn {_id, request} -> request["at"] end)
      |> Enum.take(@batch)

    for {id, request} <- due do
      claim =
        Map.delete(%{request | "attempts" => request["attempts"] + 1, "at" => now}, "wake")

      with {:ok, %{^id => ^claim}} <-
             change(fn index ->
               if index[id] == request, do: Map.put(index, id, claim), else: index
             end) do
        result = replay(id, claim, state)
        finish(id, claim["key"], result)
      end
    end

    length(due)
  end

  # Keep the request when this process does not have its worker.
  defp runnable?("worker:" <> _ = kind, workers), do: Map.has_key?(workers, kind)
  defp runnable?(_, _), do: true

  defp replay(id, request, state) do
    with {:ok, snapshot} <- Workflow.read(id),
         true <- scope(snapshot, request["kind"]) == request["key"] do
      case request["kind"] do
        "checks" ->
          Workflow.resume(snapshot)

        "worker:" <> _ = kind ->
          Workflow.resume(snapshot, worker: state.workers[kind], now: state.clock.())

        "delivery" ->
          SDLC.resume(snapshot)

        _ ->
          {:error, :invalid_plan}
      end
    else
      false -> {:error, :stale_revision}
      error -> error
    end
  end
end
