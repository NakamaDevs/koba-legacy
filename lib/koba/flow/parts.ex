defmodule Koba.Flow.Parts do
  @moduledoc """
  What the parts of `Koba.Flow.Turn` do. Each one can run two times, and the second time finds the work of
  the first one in the database. `Koba.Work.Runner` has the rules of the steps.
  """

  alias Koba.Work
  alias Koba.Work.{Attempts, Runner}

  @doc "Starts the attempt of this turn in the database, or asks the owner. No program starts here."
  def decide(%{run: id, turn: turn, step: step}) do
    run = Work.get(id)
    # An answer that comes after this read gives another number, and then the run does not wait.
    wakes = run.wakes
    if attempt(run, turn) == nil, do: Runner.take_turn(run, if(step, do: [step: step], else: []))
    attempt = attempt(run, turn)
    %{run: id, turn: turn, wakes: wakes, attempt: attempt && attempt.id}
  end

  # An open attempt of an earlier turn also belongs to this one, because a run has only one.
  defp attempt(run, turn) do
    attempts = Attempts.list(run)
    Enum.find(attempts, &(&1.turn == turn)) || Attempts.open(attempts)
  end

  @doc "Does the attempt to its end. On Rex, and for a step of the owner, it only starts it."
  def work(%{attempt: nil} = decided), do: decided

  def work(decided) do
    decided.run |> Work.get() |> Runner.work()
    decided
  end

  @doc "`next` is \"turn\" when the attempt ended, or \"pause\" when something else must occur first."
  def outcome(%{attempt: nil} = worked), do: Map.put(worked, :next, "pause")

  def outcome(worked) do
    run = Work.get(worked.run)
    attempt = Enum.find(Attempts.list(run), &(&1.id == worked.attempt))
    ended? = run.finished_at == nil and attempt != nil and not Attempts.open?(attempt)
    Map.put(worked, :next, if(ended?, do: "turn", else: "pause"))
  end
end
