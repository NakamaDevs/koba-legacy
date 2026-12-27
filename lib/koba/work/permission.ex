defmodule Koba.Work.Permission do
  @moduledoc """
  What a program can do with the API. An agent can read the key of the API, so the API never gives the
  yes of the owner for an action that the gate refused. See `docs/specs/k31-act-from-outside.md`.
  """

  alias Koba.Work.{Attempts, Evidence, Questions}

  # The list has what is permitted, so a new kind of question needs the page until a spec permits it.
  @answers ~w(product_choice koba:limit)

  @doc "If the API can answer this question. A question of a terminal has no reason."
  def answer?(%{reason: reason}), do: reason in @answers
  def answer?(_question), do: false

  @doc """
  If the API can start a ticket after this run, its newest one. A new run makes a new plan, and this
  plan could name the file that the gate refused.
  """
  def start?(nil), do: true

  def start?(run) do
    questions = Questions.all(run)
    not Enum.any?(questions, &with_the_owner?/1) and not refused?(run, questions)
  end

  # "Do it" is only for exactly that change, and "Take it out" is a no.
  defp with_the_owner?(%{reason: "koba:control"}), do: true

  defp with_the_owner?(question) do
    not answer?(question) and
      (question.state == "open" or question.closed_by == "stop" or question.answer == "Stop")
  end

  # The gate refused the last action, and the run stopped before Koba asked. Then only the state of this
  # action tells it. A question that needs the page tells it too, and `with_the_owner?/1` looks at it. A
  # limit does not: Koba asks it after actions without a result, and the API can answer it.
  defp refused?(run, questions) do
    action =
      run
      |> Attempts.list()
      |> Enum.filter(&(&1.kind == "program" and Evidence.acts?(&1.step)))
      |> List.last()

    cond do
      action == nil -> false
      Enum.any?(questions, &(&1.attempt_id == action.id and not answer?(&1))) -> false
      action.state == "returned" -> only_the_owner?(action.proof)
      true -> unknown?(action)
    end
  end

  # Without a step that can make the evidence, only the owner can permit the action.
  defp only_the_owner?(%{"missing" => [missing | _]}),
    do: missing["name"] == "control" or missing["step"] == nil

  defp only_the_owner?(_proof), do: true

  # Koba did not read the end of this action, so the gate could refuse it. A stop does not wait for the
  # last lines, and Rex can give them late or never. `status` comes only from a result that Koba read.
  defp unknown?(%{state: "failed", proof: proof}), do: (proof || %{})["status"] == nil
  defp unknown?(%{state: state}), do: state in ~w(starting working waits stopped)
end
