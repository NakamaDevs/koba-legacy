defmodule Koba.Service do
  @moduledoc """
  Records each start and each stop of Koba, so the pages can say how long Koba gave no service, and how
  long the work of a start took.

  The process writes a row at its start, and a sign of life each half minute. A normal stop writes the
  time of the stop. After a stop without this time, the last sign of life is the end. So the time without
  service is at most half a minute too long. `reconciled/2` adds the time that `Koba.Work.Server` needed
  to take the old runs again.

  An error of the database never ends a caller here. Then only the record is missing.
  """
  use GenServer

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Koba.Repo
  alias Koba.Service.Mark

  @beat 30_000
  @kept 200

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(options) do
    # A normal stop of Koba also saves the time.
    Process.flag(:trap_exit, true)
    beat = Keyword.get(options, :beat, @beat)
    state = %{id: started(), beat: beat}
    Process.send_after(self(), :beat, beat)
    {:ok, state}
  end

  @impl true
  def handle_info(:beat, state) do
    # After an outage of the database at the start, the first good beat makes the row.
    state = if state.id, do: state, else: %{state | id: started()}
    if state.id, do: safely(fn -> set(state.id, alive_at: now()) end)
    Process.send_after(self(), :beat, state.beat)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{id: nil}), do: :ok

  def terminate(_reason, %{id: id}),
    do: safely(fn -> set(id, alive_at: now(), stopped_at: now()) end)

  defp started do
    safely(fn ->
      at = now()
      last = last()
      ended = last && (last.stopped_at || last.alive_at)

      mark =
        Repo.insert!(%Mark{
          version: version(),
          started_at: at,
          alive_at: at,
          down_seconds: ended && max(DateTime.diff(at, ended), 0)
        })

      # The table keeps only the last starts.
      Repo.delete_all(from m in Mark, where: m.id <= ^(mark.id - @kept))
      mark.id
    end)
  end

  defp set(id, changes), do: Repo.update_all(from(m in Mark, where: m.id == ^id), set: changes)

  defp last, do: Repo.one(from m in Mark, order_by: [desc: m.id], limit: 1)

  defp now, do: DateTime.utc_now(:second)

  def version, do: to_string(Application.spec(:koba, :vsn))

  @doc """
  Saves how long the work of the start took, in milliseconds, and how many runs it took again. It is for
  the newest start, and only the first call of a start counts.
  """
  def reconciled(milliseconds, runs) do
    safely(fn ->
      with %Mark{reconcile_ms: nil} = mark <- last() do
        set(mark.id, reconcile_ms: milliseconds, reconciled_runs: runs, reconciled_at: now())
      end
    end)

    :ok
  end

  @doc """
  What the pages show: the newest start with its time without service and its time of reconciliation, and
  the starts before it, the newest first. Without a record, `current` is nil.
  """
  def read(limit \\ 10) do
    marks =
      safely(fn -> Repo.all(from m in Mark, order_by: [desc: m.id], limit: ^limit) end) || []

    %{current: marks |> List.first() |> view(), starts: Enum.map(marks, &view/1)}
  end

  defp view(nil), do: nil

  defp view(mark) do
    %{
      version: mark.version,
      started_at: mark.started_at,
      clean_stop_before: mark.down_seconds != nil,
      down_seconds: mark.down_seconds,
      reconcile_ms: mark.reconcile_ms,
      reconciled_runs: mark.reconciled_runs,
      reconciled_at: mark.reconciled_at
    }
  end

  # The record is not worth an error of its caller.
  defp safely(function) do
    function.()
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, DBConnection.OwnershipError] ->
      Logger.warning("Koba could not save a mark of its service: #{inspect(error.__struct__)}")
      nil
  catch
    :exit, _reason -> nil
  end
end
