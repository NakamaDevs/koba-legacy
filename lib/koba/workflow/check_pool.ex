defmodule Koba.Workflow.CheckPool do
  @moduledoc """
  Runs the check commands of the workflows, a small number at the same time.

  A caller can stop after some seconds. The command then goes on here, and the next caller with the
  same operation waits for the same result. The pool never starts an operation that it already has.
  """

  use GenServer

  @budget 2
  @visits :koba_check_visits

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "If the pool can take work."
  def alive?, do: Process.whereis(__MODULE__) != nil

  @doc "The number of commands that can work at the same time, from 1 to 4."
  def budget do
    case Application.get_env(:koba, :check_workers, @budget) do
      number when is_integer(number) -> number |> max(1) |> min(4)
      _ -> @budget
    end
  end

  @doc "The identifier of this start of Koba. A record with another one belongs to an older process."
  def instance do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        token = "#{System.pid()}:#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
        :persistent_term.put(__MODULE__, token)
        token

      token ->
        token
    end
  end

  @doc """
  Does `work` one time for the operation, and waits for its end. A second call with the same operation
  starts nothing, and waits for the first one.
  """
  def run(operation, work) when is_binary(operation) and is_function(work, 0),
    do: call({:run, operation, work})

  @doc "Waits until the operation ends here. `:idle` means that the pool does not have it."
  def wait(operation, timeout \\ :infinity) when is_binary(operation) do
    call({:wait, operation}, timeout)
  catch
    :exit, _ -> :timeout
  end

  @doc "If the pool has this operation now, in its queue or at work."
  def has?(operation) do
    call({:has?, operation}, 5_000)
  catch
    :exit, _ -> false
  end

  defp call(message, timeout \\ :infinity), do: GenServer.call(__MODULE__, message, timeout)

  @doc "Says that this process runs the checks of an attempt now, before its program starts."
  def enter(attempt) do
    :ets.insert(@visits, {attempt, self()})
    :ok
  rescue
    ArgumentError -> :ok
  end

  def leave(attempt) do
    :ets.delete(@visits, attempt)
    :ok
  rescue
    ArgumentError -> :ok
  end

  @doc "If a process runs the checks of this attempt now. An ended process counts as no."
  def visiting?(attempt) do
    match?([{_, pid}] when is_pid(pid), :ets.lookup(@visits, attempt)) and
      Process.alive?(:ets.lookup_element(@visits, attempt, 2))
  rescue
    ArgumentError -> false
  end

  @impl true
  def init(_options) do
    {:ok, supervisor} = Task.Supervisor.start_link()
    :ets.new(@visits, [:named_table, :public, :set])
    {:ok, %{supervisor: supervisor, queue: :queue.new(), jobs: %{}, tasks: %{}}}
  end

  @impl true
  def handle_call({:run, operation, work}, from, state) do
    state =
      case state.jobs[operation] do
        nil ->
          job = %{waiters: [from], work: work, state: :queued}
          state = put_in(state.jobs[operation], job)
          start(%{state | queue: :queue.in(operation, state.queue)})

        job ->
          put_in(state.jobs[operation], %{job | waiters: [from | job.waiters]})
      end

    {:noreply, state}
  end

  def handle_call({:wait, operation}, from, state) do
    case state.jobs[operation] do
      nil -> {:reply, :idle, state}
      job -> {:noreply, put_in(state.jobs[operation], %{job | waiters: [from | job.waiters]})}
    end
  end

  def handle_call({:has?, operation}, _from, state),
    do: {:reply, Map.has_key?(state.jobs, operation), state}

  @impl true
  def handle_info({ref, result}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, ended(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state),
    do: {:noreply, ended(state, ref, :lost)}

  def handle_info(_message, state), do: {:noreply, state}

  defp ended(state, ref, result) do
    case Map.pop(state.tasks, ref) do
      {nil, _} ->
        state

      {operation, tasks} ->
        {job, jobs} = Map.pop(state.jobs, operation)
        for waiter <- job.waiters, do: GenServer.reply(waiter, result)
        start(%{state | tasks: tasks, jobs: jobs})
    end
  end

  # The budget is for all tickets together, because they use the same computer.
  defp start(state) do
    with true <- map_size(state.tasks) < budget(),
         {{:value, operation}, queue} <- :queue.out(state.queue) do
      job = state.jobs[operation]
      task = Task.Supervisor.async_nolink(state.supervisor, job.work)

      start(%{
        state
        | queue: queue,
          tasks: Map.put(state.tasks, task.ref, operation),
          jobs: Map.put(state.jobs, operation, %{job | state: :working, work: nil})
      })
    else
      _ -> state
    end
  end
end
