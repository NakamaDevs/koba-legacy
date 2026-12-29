defmodule Koba.Work.Acceptance do
  @moduledoc """
  The acceptance of step 15. A session that did not build the change uses the real product, and says for each
  criterion if it passed, failed, or is not proven, with evidence for exactly the tested commit. A failed
  criterion goes back to the corrections. The owner tests only what stays: a criterion that is not proven,
  and a criterion about data, credentials, money, legal texts, or public access. It reads and writes
  nothing. See `docs/specs/k23-steps-to-the-end.md`.
  """

  alias Koba.Work.Attempts

  # A criterion about one of these stays with the owner, also when the session says that it passed.
  @risk ~r/\b(?:data loss|loss of data|destroy\w*|delet\w*|credential\w*|passkey\w*|password\w*|secret\w*|token\w*|api key\w*|money|pay\w*|price\w*|invoice\w*|billing|legal|licen[cs]e\w*|terms|privacy|public\w*)\b/i

  @doc "The commit that the acceptance tests: the one that the server has on the main branch."
  def commit(attempts) do
    handoffs = Attempts.handoffs(attempts)
    Enum.find_value([14, 13, 12], &(handoffs[&1] || %{})["commit"])
  end

  @doc "The words for the session of step 15."
  def words(attempts) do
    criteria = (Attempts.handoffs(attempts)[3] || %{})["criteria"] || []
    commit = commit(attempts)

    lines =
      Enum.map_join(criteria, "\n", fn criterion ->
        owner =
          if criterion["owner"],
            do:
              " (the spec says that only the owner can test it: #{criterion["reason"] || "no reason"})",
            else: ""

        "- #{criterion["id"]}: #{criterion["text"]}#{owner}"
      end)

    """
    You are the acceptance of this ticket. Another session built the change, and you do not get its
    explanation. Decide only from what you see. This text wins over the instructions of the step above.

    Use the real product at the commit #{commit || "of the main branch"}, in a browser, a simulator, or an
    emulator, with example data. Do not change a file of the repository, and do not correct a fault. Save
    output, pictures, and video in your scratch folder, and name the file in the evidence.

    Give one part in `acceptance` for each of these criteria:
    #{lines}

    - `passed`: you saw that it is true. Give what you did and saw as `evidence`, and the tested commit.
    - `failed`: you saw that it is not true. Give the evidence and the commit. It goes back to the corrections.
    - `not_proven`: you could not see it. Your words without evidence are `not_proven`, and so is a criterion
      that needs a real credential, a payment, or another thing that only the owner has.

    Evidence of another commit does not count. Koba asks the owner only about what stays.\
    """
  end

  @doc """
  The changes of the attempt when the acceptance saw a failed criterion, or nil. `handoff` passed the check
  of `Koba.Work.Handoff`.
  """
  def returned(handoff) do
    failed = for %{"result" => "failed"} = verdict <- handoff["acceptance"] || [], do: verdict

    if failed != [] do
      text =
        "The acceptance of step 15 failed: " <>
          Enum.map_join(failed, "; ", &"#{&1["criterion"]}: #{&1["evidence"]}")

      %{
        state: "returned",
        message: String.slice(text, 0, 1000),
        proof: %{"missing" => [%{"name" => "acceptance", "step" => 7, "text" => text}]}
      }
    end
  end

  @doc """
  The criteria that the owner must test after the acceptance, each with the reason. `attempts` are in their
  order. Without an acceptance, these are all criteria that have `owner`.
  """
  def for_owner(attempts) do
    criteria = (Attempts.handoffs(attempts)[3] || %{})["criteria"] || []
    commit = commit(attempts)
    verdicts = verdicts(attempts)
    destroys? = destroys?(attempts)

    for %{"owner" => true} = criterion <- criteria,
        why = why(criterion, verdicts[criterion["id"]], commit, destroys?),
        do: %{"id" => criterion["id"], "text" => criterion["text"], "why" => why}
  end

  defp why(criterion, verdict, commit, destroys?) do
    cond do
      verdict == nil ->
        "No acceptance looked at it."

      verdict["result"] != "passed" ->
        "The acceptance could not prove it. #{verdict["evidence"]}"

      commit != nil and verdict["commit"] != commit ->
        "The evidence of the acceptance is for another commit."

      destroys? ->
        "The change destroys data, so you decide."

      "#{criterion["text"]} #{criterion["reason"]}" =~ @risk ->
        "It is about data, credentials, money, a legal text, or public access, so you decide. " <>
          "The acceptance saw: #{verdict["evidence"]}"

      true ->
        nil
    end
  end

  # The newest acceptance that counts, by criterion.
  defp verdicts(attempts) do
    attempts
    |> Enum.filter(
      &(&1.step == 15 and &1.kind == "claude" and not &1.old and &1.state == "done" and
          is_map(&1.handoff))
    )
    |> List.last()
    |> case do
      nil -> %{}
      attempt -> Map.new(attempt.handoff["acceptance"] || [], &{&1["criterion"], &1})
    end
  end

  defp destroys?(attempts),
    do: match?(%{"data" => %{"destroys" => true}}, Attempts.handoffs(attempts)[10])
end
