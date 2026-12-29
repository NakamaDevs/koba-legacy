defmodule Koba.Observer.One do
  @moduledoc """
  Reads one ticket now, open or closed, and no other repository. One ticket has at most one read in 10 seconds,
  and all together have at most 30 in a minute, so a program that asks again and again cannot use the limit of
  GitHub or Linear. It writes nothing there. See `docs/specs/k90-one-true-state.md`.
  """
  use GenServer

  require Logger

  alias Koba.{FailedReads, Observer, Trackers, Work, Workspace}
  alias Koba.Tickets.{Read, Rules, Store}

  # In milliseconds: the time between two reads of a ticket, the longest time of one read, and a minute.
  @pause 10_000
  @limit 60_000
  @minute 60_000
  # In a minute, for all tickets.
  @most 30
  @wait 70_000

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc """
  Gives `:ok`, or `{:error, reason}`: `{:early, seconds}` until the next read can start, `:not_found`, or a text.
  The caller checks that Koba knows the repository.
  """
  def read(repository, number) do
    GenServer.call(__MODULE__, {:read, repository, to_string(number)}, @wait)
  catch
    :exit, {reason, _} when reason in [:timeout, :noproc] -> {:error, "Koba is busy"}
  end

  @doc "The time and the problem of the last read of a ticket. The read of all tickets also counts."
  def last(repository, number) do
    one = Read.get(repository, number)
    all = Observer.report(repository).last_good_read
    read_at = Enum.max([all | times(one)], &after?/2, fn -> nil end)
    failed? = one != nil and one.problem != nil and not after?(read_at, one.tried_at)
    %{read_at: read_at, problem: if(failed?, do: one.problem)}
  end

  defp times(%{started_at: %DateTime{} = at}), do: [at]
  defp times(_), do: []

  defp after?(_, nil), do: true
  defp after?(nil, _), do: false
  defp after?(a, b), do: DateTime.compare(a, b) != :lt

  @doc "The words for a person after `read/2` gave an error."
  def text({:early, seconds}) do
    "Koba read this ticket a moment ago. The next read is possible in #{seconds} #{if seconds == 1, do: "second", else: "seconds"}."
  end

  def text(:not_found), do: "The tracker has no ticket with this number."
  def text("" <> text), do: "Koba could not read this ticket: #{String.trim_trailing(text, ".")}."

  @impl true
  def init(options) do
    {:ok,
     %{
       pause: Keyword.get(options, :pause, @pause),
       limit: Keyword.get(options, :limit, @limit),
       most: Keyword.get(options, :most, @most),
       # The start of the last read of each ticket, in milliseconds.
       last: %{},
       # The reads that work now, with their callers.
       running: %{}
     }}
  end

  @impl true
  def handle_call({:read, repository, number}, from, state) do
    key = {String.downcase(repository), number}
    now = now()
    state = %{state | last: Map.filter(state.last, fn {_, at} -> now - at < @minute end)}
    left = (state.last[key] || now - state.pause) + state.pause - now
    running = Enum.find(state.running, fn {_, read} -> read.key == key end)

    cond do
      running != nil ->
        {ref, read} = running
        {:noreply, put_in(state.running[ref], %{read | from: [from | read.from]})}

      left > 0 ->
        {:reply, {:error, {:early, ceil(left / 1000)}}, state}

      map_size(state.last) >= state.most ->
        left = Enum.min(Map.values(state.last)) + @minute - now
        {:reply, {:error, {:early, max(ceil(left / 1000), 1)}}, state}

      true ->
        task =
          Task.Supervisor.async_nolink(Koba.Work.Programs, fn -> observe(repository, number) end)

        Process.send_after(self(), {:late, task.ref}, state.limit)
        read = %{key: key, repository: repository, task: task, from: [from]}

        {:noreply,
         %{
           state
           | last: Map.put(state.last, key, now),
             running: Map.put(state.running, task.ref, read)
         }}
    end
  end

  @impl true
  def handle_info({:late, ref}, state) do
    if read = state.running[ref] do
      Task.shutdown(read.task, :brutal_kill)
      {:noreply, ended(state, ref, failed(read, "it took too long"))}
    else
      {:noreply, state}
    end
  end

  def handle_info({ref, result}, state) when is_map_key(state.running, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, ended(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, state) when is_map_key(state.running, ref),
    do: {:noreply, ended(state, ref, failed(state.running[ref], "Koba had an error"))}

  def handle_info(_message, state), do: {:noreply, state}

  defp ended(state, ref, result) do
    {read, running} = Map.pop!(state.running, ref)
    for from <- read.from, do: GenServer.reply(from, result)
    %{state | running: running}
  end

  defp failed(%{repository: repository, key: {_, number}}, text) do
    problem(repository, number, text)
  rescue
    # An outage of the database must not end this process, because it keeps the times.
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, text}
  end

  @doc false
  def observe(repository, number) do
    read = Application.get_env(:koba, :read_one, &Trackers.one/3)
    # The newer read wins, so this is the time before the question.
    started_at = DateTime.utc_now()

    case read.(repository, number, Workspace.config()) do
      {:ok, %{issue: issue, tags: tags, closed_at: closed_at}} ->
        Read.save(repository, issue.number,
          tried_at: started_at,
          problem: nil,
          started_at: started_at,
          ticket: Store.dump(issue, Rules.infer(issue, tags: tags)),
          # Linear also gives milliseconds.
          closed_at: closed_at && DateTime.truncate(closed_at, :second)
        )

        Observer.broadcast()
        if closed_at, do: Work.Server.closed_tickets()
        :ok

      {:error, :not_found} ->
        problem(repository, number, "the tracker has no ticket with this number")
        {:error, :not_found}

      {:error, reason} ->
        Logger.warning("read of #{repository} #{number} failed: #{inspect(reason)}")
        problem(repository, number, FailedReads.reason({:error, reason}))
    end
  end

  # A number that Koba does not know gets no row. The state stays the same.
  defp problem(repository, number, text) do
    # GitHub has numbers, and Linear has texts.
    known = if number =~ ~r/\A\d+\z/, do: String.to_integer(number), else: number

    if match?({:ok, _}, Observer.ticket(repository, known)) do
      Read.save(repository, number, tried_at: DateTime.utc_now(), problem: text)
      Observer.broadcast()
    end

    {:error, text}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
