defmodule Koba.Observer.Poller do
  @moduledoc """
  Reads the tickets of each repository at the start and then every 30 minutes.
  A repository that the workspace finds later gets its first read at once.
  """
  use GenServer
  require Logger

  alias Koba.{FailedReads, Observer, Tasks, Unplaced, Workspace}

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Workspace.subscribe()
    {:ok, nil, {:continue, :read}}
  end

  @impl true
  def handle_continue(:read, state), do: read(state)

  @impl true
  def handle_info(:read, state), do: read(state)

  # Many clicks can come before the first read starts, and they must not make a queue of reads. A read that
  # is open here is a broken one, because only this process reads.
  def handle_info(:run_now, state) do
    if !match?(%{until: %DateTime{}}, Tasks.rest(Tasks.find("read-tickets"))),
      do: observe_all("manual")

    {:noreply, state}
  end

  def handle_info(:workspace_observed, state) do
    Observer.read(Workspace.sources() -- Observer.names())
    {:noreply, state}
  end

  # Koba made a ticket there.
  def handle_info({:read, repository}, state) do
    Observer.read([repository])
    {:noreply, state}
  end

  # A repository with no open issue is not a source, but its last tickets must go.
  defp observe_all(trigger) do
    record(trigger, [
      {"tickets",
       fn ->
         (Observer.names() ++ Workspace.sources()) |> Enum.uniq() |> Observer.read() |> result()
       end},
      {"unplaced",
       fn ->
         with {:error, reason} <- Unplaced.observe() do
           Logger.warning("read of the tickets with no repository failed: #{inspect(reason)}")
           {:error, FailedReads.reason({:error, reason})}
         end
       end}
    ])
  end

  # `Koba.Tasks.read/2` decides if a regular read starts.
  defp record("schedule", steps), do: Tasks.read("read-tickets", steps)
  defp record(trigger, steps), do: Tasks.record("read-tickets", trigger, steps)

  defp read(state) do
    observe_all("schedule")
    Process.send_after(self(), :read, Tasks.read_interval())
    {:noreply, state}
  end

  @doc "What the page of the task says about the results of `Koba.Observer.read/1`."
  def result(results) do
    if text = FailedReads.text(results),
      do: {:error, text},
      else: {:ok, "Repositories: #{length(results)}"}
  end
end
