defmodule Koba.Work.PageTimes do
  @moduledoc """
  The time that Koba needs for a page, for the comparison of `Koba.Work.Metrics` (#132).

  Phoenix measures each request of a page. This process counts these times in memory, and adds them to the
  row of the day one time in a minute. A row has the number of the requests, the sum of their times, and the
  slowest one. It has no path, no person, and no text of a page.
  """
  use GenServer

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo

  @event [:phoenix, :router_dispatch, :stop]
  @save 60_000
  @empty %{requests: 0, total_ms: 0, slowest_ms: 0}

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  The mean time and the slowest time of the pages from `from` to `to`, in milliseconds, with the number of the
  requests. Nil when Koba measured no page in this time.
  """
  def read(%DateTime{} = from, %DateTime{} = to) do
    {first, last} = {DateTime.to_date(from), DateTime.to_date(to)}

    row =
      Repo.one(
        from p in "page_times",
          where: p.day > ^first and p.day <= ^last,
          select: %{
            requests: sum(p.requests),
            total_ms: sum(p.total_ms),
            slowest_ms: max(p.slowest_ms)
          }
      )

    case row do
      %{requests: requests} when is_integer(requests) and requests > 0 ->
        %{
          requests: requests,
          mean_ms: round(Decimal.to_float(Decimal.new(row.total_ms)) / requests),
          slowest_ms: row.slowest_ms
        }

      _ ->
        nil
    end
  end

  @doc "Adds measured requests to the row of a day."
  def add(%Date{} = day, %{requests: requests, total_ms: total, slowest_ms: slowest})
      when requests > 0 do
    Repo.insert_all(
      "page_times",
      [%{day: day, requests: requests, total_ms: total, slowest_ms: slowest}],
      on_conflict:
        from(p in "page_times",
          update: [
            set: [slowest_ms: fragment("greatest(?, EXCLUDED.slowest_ms)", p.slowest_ms)],
            inc: [requests: ^requests, total_ms: ^total]
          ]
        ),
      conflict_target: :day
    )

    :ok
  end

  def add(_day, _numbers), do: :ok

  @doc "The numbers with one more request of this time."
  def count(numbers, ms) do
    %{
      requests: numbers.requests + 1,
      total_ms: numbers.total_ms + ms,
      slowest_ms: max(numbers.slowest_ms, ms)
    }
  end

  @impl true
  def init(nil) do
    # So that `terminate` runs at the end of Koba.
    Process.flag(:trap_exit, true)
    :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach(__MODULE__, @event, &__MODULE__.observe/4, self())
    Process.send_after(self(), :save, @save)
    {:ok, @empty}
  end

  @impl true
  def terminate(_reason, numbers) do
    :telemetry.detach(__MODULE__)
    save(numbers)
  end

  @doc false
  # The request runs this. An error here would remove the handler, so it only sends a message. Only a page
  # counts: the API and the files have other times.
  def observe(_event, %{duration: duration}, %{plug: Phoenix.LiveView.Plug}, receiver) do
    send(receiver, {:page, System.convert_time_unit(duration, :native, :millisecond)})
    :ok
  end

  def observe(_event, _measurements, _metadata, _receiver), do: :ok

  @impl true
  def handle_info({:page, ms}, numbers), do: {:noreply, count(numbers, ms)}

  def handle_info(:save, numbers) do
    Process.send_after(self(), :save, @save)
    save(numbers)
    {:noreply, @empty}
  end

  def handle_info(_message, numbers), do: {:noreply, numbers}

  # A database that does not answer loses the numbers of one minute, and not the process.
  defp save(numbers) do
    add(Date.utc_today(), numbers)
  rescue
    _error -> :ok
  catch
    :exit, _reason -> :ok
  end
end
