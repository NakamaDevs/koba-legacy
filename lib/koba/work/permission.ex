defmodule Koba.Work.Permission do
  @moduledoc """
  What a program can do with the API. An agent can read the key of the API, so the API never gives the
  yes of the owner for an action that the gate refused. See `docs/specs/k31-act-from-outside.md`.
  """

  alias Koba.Work.{Attempts, Questions}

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

  def start?(run),
    do: not Enum.any?(Questions.all(run), &with_the_owner?/1) and not refused?(run)

  # "Do it" is only for exactly that change, and "Take it out" is a no.
  defp with_the_owner?(%{reason: "koba:control"}), do: true

  defp with_the_owner?(question) do
    not answer?(question) and
      (question.state == "open" or question.closed_by == "stop" or question.answer == "Stop")
  end

  # The gate refused, and the run stopped before Koba asked. Without a step, only the owner can permit it.
  defp refused?(run) do
    case run |> Attempts.list() |> List.last() do
      %{state: "returned", old: false, proof: %{"missing" => [missing | _]}} ->
        missing["name"] == "control" or missing["step"] == nil

      _ ->
        false
    end
  end
end
