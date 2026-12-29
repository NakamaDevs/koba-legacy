defmodule Koba.Tasks.Server do
  @moduledoc """
  Starts each review at its time or by hand, and closes the run when its process ends. What
  cannot start now waits in a list, which a restart of Koba empties. In an outage of the database, this
  process stays and tries again, because its end would also end the reviews that work.
  """
  use GenServer
  require Logger

  alias Koba.{Database, Tasks, Upkeep}
  alias Koba.Tasks.{Program, Review, Schedule}

  @interval :timer.seconds(20)
  @at_a_time 3

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @doc "Starts a run by hand, or puts it in the queue: `{:ok, :started | :queued}`."
  def start(task, choice \\ nil), do: call({:start, task, choice})
  def stop(run_id), do: call({:stop, run_id})

  @doc "Runs one step again in a run that ended, for some of its projects."
  def start_step(task, run, key, item_ids), do: call({:step, task, run.id, key, item_ids})

  @doc "What waits: `:number`, `:task`, and `:about`."
  def queue do
    case call(:queue) do
      queue when is_list(queue) -> queue
      _ -> []
    end
  end

  def remove(number), do: call({:remove, number})

  defp call(message) do
    GenServer.call(__MODULE__, message)
  catch
    :exit, {:noproc, _} -> {:error, "The tasks of Koba are not on"}
    :exit, {:timeout, _} -> {:error, Database.text()}
  end

  @impl true
  def init(options) do
    Tasks.interrupt_open_runs()

    state = %{
      active: %{},
      queue: [],
      work: options[:work] || (&run/2),
      step: options[:step] || (&step/4),
      tick?: Keyword.get(options, :tick?, true)
    }

    if state.tick?, do: send(self(), :tick)
    {:ok, state}
  end

  # Each kind of task has its module. See `Koba.Tasks.programs/0` for a new kind.
  defp run(run, task) do
    cond do
      Tasks.board?(task) -> Upkeep.preview(run, task)
      Tasks.program?(task) -> Program.run(run, task)
      true -> Review.run(run, task)
    end
  end

  defp step(run, task, key, items) do
    cond do
      Tasks.board?(task) -> Upkeep.step(run, task, key, items)
      Tasks.program?(task) -> Program.step(run, task, key, items)
      true -> Review.run_step(run, task, key, items)
    end
  end

  # A job is a whole run, or a step by hand in a run that ended.
  @impl true
  def handle_call({:start, task, choice}, _from, state),
    do: ask(%{id: {:start, task["id"]}, task: task, about: "a new run", choice: choice}, state)

  def handle_call({:step, task, run_id, key, item_ids}, _from, state) do
    count = length(item_ids)
    projects = if count == 1, do: "1 project", else: "#{count} projects"
    name = Tasks.step_name(key)
    about = if Tasks.review?(task), do: "#{name}, #{projects}", else: name
    ask(%{id: {:step, run_id, key, item_ids}, task: task, run_id: run_id, about: about}, state)
  end

  def handle_call({:stop, id}, _from, state) do
    case Enum.find(state.active, fn {_, active} -> active.run_id == id end) do
      nil ->
        {:reply, {:error, "This run is not active"}, state}

      {_, active} ->
        Process.exit(active.pid, {:shutdown, :stopped})
        {:reply, :ok, state}
    end
  end

  def handle_call(:queue, _from, state), do: {:reply, state.queue, state}

  def handle_call({:remove, number}, _from, state) do
    {removed, queue} = Enum.split_with(state.queue, &(&1.number == number))

    # The owner accepted these changes, and they do not start now.
    closed =
      Database.attempt(fn ->
        for %{run_id: id} <- removed, do: Upkeep.close_run(id, "stopped")
      end)

    case closed do
      {:ok, _} ->
        Tasks.broadcast(:queue)
        {:reply, :ok, %{state | queue: queue}}

      {:error, :outage} ->
        {:reply, {:error, Database.text()}, state}
    end
  end

  defp ask(job, state) do
    cond do
      Enum.any?(state.queue, &(&1.id == job.id)) ->
        {:reply, {:ok, :queued}, state}

      free?(job, state) ->
        case try_begin(job, state) do
          {:ok, state} -> {:reply, {:ok, :started}, state}
          {:error, :outage} -> {:reply, {:error, Database.text()}, state}
        end

      true ->
        job = Map.put(job, :number, System.unique_integer([:positive, :monotonic]))
        Tasks.broadcast(:queue)
        {:reply, {:ok, :queued}, %{state | queue: state.queue ++ [job]}}
    end
  end

  # A run has one job at a time, and a task has one new run at a time. A board has only one job of each kind.
  defp free?(job, state) do
    active = Map.values(state.active)

    length(active) < @at_a_time and
      not Enum.any?(active, fn other ->
        same? = other.task["id"] == job.task["id"]

        cond do
          Tasks.board?(job.task) -> same?
          job[:run_id] -> other.run_id == job.run_id
          true -> other.new? and same?
        end
      end)
  end

  @impl true
  def handle_info(:tick, state) do
    if state.tick?, do: Process.send_after(self(), :tick, @interval)
    {:noreply, start_due(state, DateTime.utc_now(:second))}
  end

  # For tests, with a time.
  def handle_info({:tick, now}, state), do: {:noreply, start_due(state, now)}

  def handle_info({:DOWN, ref, :process, _pid, reason} = message, state)
      when is_map_key(state.active, ref) do
    {active, rest} = Map.pop!(state.active, ref)

    closed =
      Database.attempt(fn ->
        case reason do
          :normal -> :ok
          {:shutdown, :stopped} -> Tasks.close(active.run_id, "stopped", nil)
          _ -> Tasks.close(active.run_id, "failed", "Koba had an error in this run")
        end
      end)

    case closed do
      {:ok, _} ->
        {:noreply, start_queue(%{state | active: rest})}

      {:error, :outage} ->
        Process.send_after(self(), message, @interval)
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp start_queue(state) do
    Enum.reduce(state.queue, state, fn job, state ->
      with true <- free?(job, state),
           {:ok, state} <- try_begin(job, %{state | queue: List.delete(state.queue, job)}) do
        state
      else
        _ -> state
      end
    end)
  end

  # While the server has the schedule, this computer starts only what a person asked for. See
  # `Koba.History.Lease`.
  defp start_due(state, now) do
    if Koba.History.Lease.here?(), do: start_due_here(state, now), else: start_queue(state)
  end

  # All schedules get their first look, also while a run is active.
  defp start_due_here(state, now) do
    due =
      Database.attempt(fn ->
        for task <- Tasks.reviews() ++ Tasks.boards() ++ Tasks.programs(),
            task["schedule"] || task["minutes"],
            setting = Tasks.setting(task, now),
            slot = due(task, setting, now),
            do: %{id: {:start, task["id"]}, task: task, slot: slot}
      end)

    # After an outage, the jobs of the queue also start here. Without one, they started already.
    with {:ok, due} <- due do
      Enum.reduce(due, start_queue(state), fn job, state ->
        with true <- free?(job, state), {:ok, state} <- try_begin(job, state) do
          state
        else
          _ -> state
        end
      end)
    else
      {:error, :outage} -> state
    end
  end

  defp try_begin(job, state), do: Database.attempt(fn -> begin(job, state) end)

  # A task with minutes runs again some time after the end of its last run.
  defp due(%{"minutes" => _} = task, setting, now) do
    if !setting.paused and Tasks.interval_due?(task, now), do: now
  end

  defp due(task, setting, now) do
    slot = task["schedule"] |> Schedule.last(Schedule.to_local(now)) |> Schedule.to_utc()

    if !setting.paused and DateTime.compare(slot, setting.since) != :lt and
         !Tasks.slot_done?(task["id"], slot),
       do: slot
  end

  defp begin(%{run_id: run_id, id: {:step, _, key, item_ids}, task: task}, state) do
    case Tasks.reopen(task["id"], run_id) do
      nil -> state
      run -> work(run, task, false, fn -> state.step.(run, task, key, item_ids) end, state)
    end
  end

  defp begin(%{task: task} = job, state) do
    slot = job[:slot]
    run = Tasks.open(task["id"], if(slot, do: "schedule", else: "manual"), slot, job[:choice])
    work(run, task, true, fn -> state.work.(run, task) end, state)
  end

  defp work(run, task, new?, work, state) do
    {:ok, pid} = Task.Supervisor.start_child(Koba.Tasks.Runs, work, restart: :temporary)
    active = %{task: task, run_id: run.id, new?: new?, pid: pid}
    put_in(state.active[Process.monitor(pid)], active)
  end
end
