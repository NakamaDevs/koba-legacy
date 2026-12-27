defmodule Koba.Observer.Once do
  @moduledoc """
  Reads the open tickets of one repository now, for a ticket that Koba does not know yet. It does one read
  at a time, and does not read the same repository again directly after it. So a program that asks again and
  again cannot use the limit of GitHub or Linear. See `docs/specs/k31-act-from-outside.md`.
  """
  use GenServer
  require Logger

  alias Koba.Observer

  # In milliseconds: the time between two reads of a repository, and the longest time of one read.
  @pause 10_000
  @limit 60_000
  # A read of another repository can come first.
  @wait 110_000

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc """
  Gives `:ok`, or `{:error, reason}`: `{:early, seconds}` until the next read can start, `:failed`, or
  `:busy`. The caller checks that Koba knows the repository.
  """
  def read(repository) do
    GenServer.call(__MODULE__, {:read, repository}, @wait)
  catch
    :exit, {:timeout, _} -> {:error, :busy}
  end

  @impl true
  def init(options) do
    {:ok,
     %{
       pause: Keyword.get(options, :pause, @pause),
       limit: Keyword.get(options, :limit, @limit),
       last: %{}
     }}
  end

  @impl true
  def handle_call({:read, repository}, _from, state) do
    left = (state.last[repository] || now() - state.pause) + state.pause - now()

    if left > 0 do
      {:reply, {:error, {:early, ceil(left / 1000)}}, state}
    else
      result = observe(repository, state.limit)
      {:reply, result, %{state | last: Map.put(state.last, repository, now())}}
    end
  end

  # An error of the read must not end this process, because it keeps the times.
  defp observe(repository, limit) do
    task = Task.Supervisor.async_nolink(Koba.Work.Programs, fn -> Observer.read([repository]) end)

    case Task.yield(task, limit) || Task.shutdown(task, :brutal_kill) do
      {:ok, [{_repository, :ok}]} ->
        :ok

      # `Observer.read/1` already wrote the reason to the log.
      {:ok, _} ->
        {:error, :failed}

      other ->
        reason = if other == nil, do: "it took too long", else: "Koba had an error"
        Logger.warning("read of #{repository} failed: #{reason}")
        {:error, :failed}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
