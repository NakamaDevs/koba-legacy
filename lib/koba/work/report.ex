defmodule Koba.Work.Report do
  @moduledoc """
  Tells the tracker the results of a run with steps: the last report as a comment, and the state done when
  each criterion has a proof. `tracker_writes: false` in `koba.json` turns it off for a repository. See
  `docs/specs/k23-steps-to-the-end.md`.
  """

  alias Koba.Planner.Tracker
  alias Koba.Work.Attempts

  # GitHub refuses a comment with more than 65,536 characters.
  @limit 60_000

  @doc """
  Writes one time, and gives a sentence for the owner that says what the tracker has now. The proof of the
  last attempt keeps the result, so a second look at the end of the run writes nothing.
  """
  def tell(run, attempts) do
    last = List.last(attempts)

    cond do
      last == nil ->
        nil

      said = (last.proof || %{})["tracker"] ->
        said["text"]

      not Koba.TrackerWrites.on?(run.repository) ->
        "The ticket in the tracker did not change. Write the results there, and set the ticket to done."

      true ->
        text = write(run, last)
        Attempts.update(last, proof: Map.put(last.proof || %{}, "tracker", %{"text" => text}))
        text
    end
  end

  defp write(run, last) do
    tracker = Application.get_env(:koba, :tracker_report, Tracker)
    complete? = run.left_open == []

    case tracker.comment(run.repository, run.number, comment(last.message)) do
      :ok when complete? ->
        case tracker.done(run.repository, run.number) do
          :ok ->
            "Koba wrote the results to the ticket in the tracker, and set it to done."

          {:error, reason} ->
            "Koba wrote the results to the ticket in the tracker. It could not set the ticket to done: " <>
              "#{reason}. Set it to done yourself."
        end

      :ok ->
        "Koba wrote the results to the ticket in the tracker. The ticket stays open, because a criterion " <>
          "has no proof."

      {:error, reason} ->
        "The ticket in the tracker did not change: #{reason}. Write the results there, and set the " <>
          "ticket to done."
    end
  end

  defp comment(nil), do: "Koba finished the steps of this ticket. It has no report."

  defp comment(text) when byte_size(text) > @limit,
    do: (text |> binary_part(0, @limit) |> String.replace_invalid("")) <> "\n\n[cut]"

  defp comment(text), do: text
end
