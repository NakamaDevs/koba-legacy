defmodule Koba.Flow.Engine do
  @moduledoc """
  Takes a run from one durable turn to the next. See `docs/specs/k48-durable-steps.md`.

  The run in the database has the number of its turn, and Jido has the state of this turn. So a new Koba
  goes on from there. Jido does not wake a run by itself: this module does it, after a start of Koba and
  after an answer.
  """

  import Ecto.Query, only: [from: 2]

  alias Jido.{Durable, Signal}
  alias Koba.Flow.{Pause, Turn}
  alias Koba.{Database, Repo, Work}
  alias Koba.Work.{Attempts, Run}

  @jido Koba.Jido

  @doc "The engine of a new run. The setting is off at the start."
  def new, do: if(Application.get_env(:koba, :durable_steps, false), do: "flow", else: "runner")

  @doc "Something new is there for this run, such as an answer. With `:step`, it goes to this step."
  def go(run, options \\ []) do
    wake(run)
    if options[:step], do: next(Work.get(run.id), options[:step])
    resume(run)
  end

  @doc """
  A run that waits now must look again. This comes before an answer is in the database, so a stop of Koba
  between the two does not lose it.
  """
  def wake(run) do
    Repo.update_all(from(r in Run, where: r.id == ^run.id), inc: [wakes: 1])
    :ok
  end

  @doc "Goes on with a run, also after a new start of Koba. When another process does it, this ends at once."
  def resume(run) do
    run = Work.get(run.id)
    if run.finished_at == nil, do: turn(run), else: :ok
  end

  @doc "On Rex, a step ends without this process. Then the next turn starts."
  def looked(run) do
    run = Work.get(run.id)

    if run.place == "rex" and run.finished_at == nil and run.queued_at == nil and
         run.state != "waits" and
         Attempts.open(Attempts.list(run)) == nil,
       do: go(run),
       else: :ok
  end

  defp turn(run) do
    case start(run, Turn, "turn", %{run: run.id, turn: run.turn, step: run.turn_step}) do
      {:ok, %{state: :completed, ref: ref}} ->
        {:ok, result} = Durable.result(@jido, ref)
        if result.next == "turn", do: next(run), else: pause(run, result.wakes)
        if result.next == "turn", do: resume(run), else: :ok

      other ->
        failed(run, other)
    end
  end

  # The wait opens first, and then this looks for something new. `go/2` does it in the other order, so one
  # of the two sees the other.
  defp pause(run, wakes) do
    case start(run, Pause, "pause", %{run: run.id, turn: run.turn}) do
      {:ok, %{state: :waiting, ref: ref, waits: [wait]}} ->
        now = Work.get(run.id)

        if now.wakes > wakes and now.finished_at == nil and now.turn == run.turn do
          signal = signal!("koba.run.go", %{run: run.id, turn: run.turn}, id(run, "go"))

          # Another process can be first, with the same Signal. Then the database accepts one next turn.
          _ = Durable.signal(@jido, ref, wait.id, signal)
          next(run)
          resume(run)
        else
          :ok
        end

      {:ok, %{state: :completed}} ->
        next(run)
        resume(run)

      other ->
        failed(run, other)
    end
  end

  defp start(run, flow, kind, data) do
    # Jido starts after the database answers, see `Koba.Application`. The server tries again, as after an outage.
    if Process.whereis(@jido) == nil,
      do: raise(DBConnection.ConnectionError, "Jido does not work now")

    signal = signal!("koba.run.#{kind}", data, id(run, kind))
    Durable.start(@jido, flow, signal, id: signal.id)
  end

  # Another process works on this turn now, and it looks for something new at its end.
  defp failed(_run, {:error, :execution_busy}), do: :ok

  # A new version of Koba can have another Flow for this turn. The database has all that a new turn needs.
  defp failed(run, {:error, :execution_definition_changed}) do
    next(run, step(run))
    resume(run)
  end

  # Jido does not repeat a turn that failed, so the next start of this run needs a new turn. An outage of the
  # database is not a failure of the step: `Koba.Work.Server` goes on after it when it sees its error.
  defp failed(run, other) do
    text = inspect(reason(other), limit: :infinity, printable_limit: 2_000)
    next(run, step(run))

    if text =~ ~r/DBConnection\.ConnectionError|#{Enum.join(Database.codes(), "|")}/,
      do:
        raise(DBConnection.ConnectionError, "The turn #{run.turn} of run #{run.id} had an outage"),
      else: raise("The turn #{run.turn} of run #{run.id} failed: #{text}")
  end

  defp reason({:ok, %{ref: ref}}), do: Durable.result(@jido, ref)
  defp reason(other), do: other

  # The step that the owner selected, when this turn did not start it.
  defp step(run) do
    if not Enum.any?(Attempts.list(run), &(&1.turn == run.turn)), do: run.turn_step
  end

  # Only one process can take a run to its next turn.
  defp next(run, step \\ nil) do
    from(r in Run, where: r.id == ^run.id and r.turn == ^run.turn)
    |> Repo.update_all(set: [turn: run.turn + 1, turn_step: step])

    :ok
  end

  defp id(run, kind), do: "#{run.id}/#{run.turn}/#{kind}"

  # The same turn must give the same Signal, because Jido compares it. So it has no time.
  defp signal!(type, data, id) do
    {:ok, signal} = Signal.new(type, data, id: id, source: "/koba/runs")
    signal
  end
end
