defmodule Koba.Work.Permission do
  @moduledoc """
  What a program can do with the API. An agent can read the key of the API, so the API never gives the
  yes of the owner for an action that the gate refused. See `docs/specs/k31-act-from-outside.md`.
  """

  alias Koba.Work.{Attempts, Evidence, Next, Questions}

  # The list has what is permitted, so a new kind of question needs the page until a spec permits it.
  @answers ~w(product_choice koba:limit)

  @doc "If the API can answer this question. A question of a terminal has no reason."
  def answer?(%{reason: reason}), do: reason in @answers
  def answer?(_question), do: false

  @doc """
  If the API can start a ticket after this run, its newest one. A new run makes a new plan, and this
  plan could name the file that the gate refused. So this says what is permitted, and each other state
  needs the page. The tables of decision 11 have the same lines.
  """
  def start?(nil), do: true

  def start?(run), do: start?(Attempts.list(run), Questions.all(run))

  @doc "The same rule for the attempts of a run, in their order, and its questions."
  def start?(attempts, questions) do
    Enum.all?(questions, &(answer?(&1) or decided?(&1))) and
      attempts
      |> last_actions()
      |> Enum.all?(&(result?(&1) or evidence?(&1, attempts, questions)))
  end

  # The owner decided it on the page or in the terminal, or its commit is gone. "Do it" for a control
  # file is only for exactly that change, and "Take it out" is a no.
  defp decided?(%{reason: "koba:control"}), do: false
  defp decided?(%{answer: "Stop"}), do: false
  defp decided?(%{state: "answered", closed_by: "answer"}), do: true
  defp decided?(%{state: "closed", closed_by: by}), do: by in ~w(message terminal replaced)
  defp decided?(_question), do: false

  # The last action of each step that acts. These other kinds have no gate, and they are not an action.
  defp last_actions(attempts) do
    attempts
    |> Enum.filter(&(Evidence.acts?(&1.step) and &1.kind not in ~w(claude fix owner)))
    |> Map.new(&{&1.step, &1})
    |> Map.values()
  end

  # Koba read the final result, and the gate did not refuse the action.
  defp result?(%{state: state}) when state in ~w(done nothing_to_do base handed_over), do: true
  defp result?(%{state: "failed", proof: %{"status" => _} = proof}), do: failed?(proof)
  defp result?(_action), do: false

  # The gate permitted the action, and the action failed. Status 10 only says that it waits: the program
  # runs again, with a new check.
  defp failed?(%{"result" => "failed", "status" => status}),
    do: status in 1..255 and status != 10

  # The program ended before the gate (1, or 13 for a rule), or after an action that is done. A gate that
  # ends without a decision has another status.
  defp failed?(%{"result" => "done", "status" => status}), do: status in [1, 13]
  defp failed?(%{"result" => _}), do: false
  defp failed?(%{"status" => status}), do: status in [1, 13]

  # The gate refused the action, and not because of a control file. The owner decided about it, or a step
  # can make all that is missing.
  defp evidence?(
         %{state: "returned", proof: %{"missing" => [_ | _] = missing}} = action,
         all,
         asked
       ) do
    Enum.all?(missing, &(&1["name"] != "control")) and
      (Enum.any?(asked, &(&1.attempt_id == action.id and yes?(&1))) or
         (Enum.all?(missing, &(&1["step"] in 1..20)) and
            (List.last(all).id != action.id or goes_on?(all))))
  end

  defp evidence?(_action, _attempts, _questions), do: false

  defp yes?(question), do: question.reason == "koba:evidence" and decided?(question)

  # Koba did not go on after this refusal yet. After the same refusal again, it asks the owner.
  defp goes_on?(attempts) do
    case Next.after_last(attempts) do
      {:start, _step} -> true
      {:ask, :limit, _step, _text} -> true
      _ -> false
    end
  end
end
