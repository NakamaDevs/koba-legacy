defmodule Koba.Releases.Server do
  @moduledoc """
  Takes each release task from one part to the next. The database says which part is next, and the folder of a part
  says how it ended. So a new Koba goes on where the other one stopped. See
  `docs/specs/k86-release-in-the-queue.md`.
  """
  use GenServer

  require Logger

  alias Koba.{Database, Releases, Work}
  alias Koba.Releases.{Automatic, Program, Task}
  alias Koba.Work.Heavy

  @tick :timer.seconds(3)
  # Many changes come at the same time, and one look is enough for them.
  @pause 300
  @tasks Koba.Work.Programs

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(options) do
    Work.subscribe()
    tick = Keyword.get(options, :tick, @tick)
    automatic = Keyword.get(options, :automatic, &Automatic.look/0)
    # `works` has the process of each task, by its reference.
    {:ok, later(%{timer: nil, tick: tick, works: %{}, automatic: automatic, looks: nil}, 0)}
  end

  @impl true
  def handle_info(:look, state) do
    {:noreply, state |> look() |> later(state.tick)}
  end

  def handle_info(:work_changed, state) do
    left = Process.read_timer(state.timer)
    {:noreply, if(left && left > @pause, do: later(state, @pause), else: state)}
  end

  def handle_info({ref, _result}, state) when is_reference(ref), do: {:noreply, state}

  def handle_info({:DOWN, ref, :process, _, reason}, state) do
    if reason != :normal,
      do: Logger.warning("A part of a release ended with an error. Koba looks again.")

    looks = if state.looks == ref, do: nil, else: state.looks
    # After an error, the usual wait keeps a second one away.
    wait = if reason == :normal, do: 0, else: state.tick
    {:noreply, later(%{state | works: Map.delete(state.works, ref), looks: looks}, wait)}
  end

  defp later(state, wait) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :look, wait)}
  end

  # In an outage of the database, the next look tries again.
  defp look(state) do
    state = automatic(state)

    case Database.attempt(&Releases.working/0) do
      {:ok, tasks} -> Enum.reduce(tasks, state, &look/2)
      _ -> state
    end
  end

  defp look(task, state) do
    part = Task.next(task)

    cond do
      task.id in Map.values(state.works) ->
        if part == "local", do: Database.attempt(fn -> say(task) end)
        state

      part == nil ->
        state

      true ->
        work = fn -> Database.wait(fn -> work(task.id, part, Task.state(task, part)) end) end
        %{ref: ref} = Elixir.Task.Supervisor.async_nolink(@tasks, work)
        %{state | works: Map.put(state.works, ref, task.id)}
    end
  end

  defp say(task) do
    if Task.state(task, "local") == "works", do: Releases.waits(task, Program.waits(task))
  end

  # The program of another Koba can still work.
  defp work(id, part, "works"), do: id |> Releases.get() |> program(part)

  defp work(id, part, _waits) do
    # The measure of the computer can take a second.
    measure = if Task.heavy?(part), do: Heavy.measure()

    case Releases.begin(id, measure) do
      {:ok, task, part} -> program(task, part)
      :wait -> :ok
    end
  end

  defp program(task, part) do
    {status, result} = Program.run(task, part)
    n = task.parts[part]["n"]

    with {:ok, task} <- Database.wait(fn -> Releases.ended(task.id, part, n, status, result) end) do
      if task.state in ~w(done nothing), do: Program.clean(task)
      # A step of a ticket can wait for the lock, or for the place of the Check.
      Work.Server.places()
    end
  end

  # One look at a time, because it reads the server of each automatic repository.
  defp automatic(%{looks: nil} = state) do
    look = state.automatic
    %{ref: ref} = Elixir.Task.Supervisor.async_nolink(@tasks, fn -> Database.attempt(look) end)
    %{state | looks: ref}
  end

  defp automatic(state), do: state
end
