defmodule Koba.RunsReview.Hold do
  @moduledoc """
  Holds the active runs that a cause makes wrong, until the correction of the cause is done. The judge says
  for each group if its cause makes the active runs wrong (`hold` of `Koba.RunsReview.Group`). Without this
  word, nothing holds.

  The hold is a reason of `Koba.Work.Queue.hold/4`, as the pause of the queue and the limit of the account
  are. So it applies only between two steps: an open step goes on to its end, and the next step does not
  start. A run that reached its push (step 12) is not held, so a push, a merge, a release, and a deployment
  always end. The queue asks again at each look, so the run continues by itself when the ticket of the
  correction has a run that is done. The owner can continue a run before that with `continue/1`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Planner.Source
  alias Koba.{Repo, RunsReview, Work}
  alias Koba.RunsReview.Group

  # From this step, a run integrates its change. See `Koba.Work.Queue`.
  @push 12

  @doc """
  Why the review holds this step of a run: `{:correction, ticket, title}`, or nil. `ticket` has the repository
  and the number of the ticket that corrects the cause, and `title` says what the review found.
  """
  def reason(%{mode: "steps"} = run, step) when is_integer(step) and step < @push do
    case groups(run) do
      [] ->
        nil

      groups ->
        # A ticket of the review corrects a cause, so no other cause holds it.
        if {String.downcase(run.repository), run.number} in RunsReview.own(),
          do: nil,
          else: Enum.find_value(groups, &open(&1, run))
    end
  end

  def reason(_run, _step), do: nil

  @doc """
  The owner continues a run before the correction is done. The causes that hold it now do not hold it again.
  It gives `{:ok, run}`, or `{:error, text}` when the run does not wait for a correction.
  """
  def continue(%{held: "correction", finished_at: nil} = run) do
    keys = for group <- groups(run), do: group.key

    Repo.update_all(from(g in Group, where: g.key in ^keys),
      push: [continued: run.id]
    )

    # The queue looks at the held steps now, so the step starts at once.
    Work.Server.places()
    {:ok, run}
  end

  def continue(_run), do: {:error, "This run does not wait for a correction."}

  # The groups with a ticket whose cause makes the runs of this repository wrong.
  defp groups(run) do
    Repo.all(
      from g in Group,
        where:
          g.hold and g.state == "ticket" and g.kind != "simplification" and
            fragment("lower(?)", g.repository) == ^String.downcase(run.repository) and
            ^run.id not in g.continued,
        order_by: g.ticketed_at
    )
  end

  # The correction is open while no run of its ticket is done. The ticket does not wait for itself.
  defp open(group, run) do
    with %{} = plan <- Source.plan(RunsReview.plan_key(group)),
         %{number: "" <> number} <- Source.item(plan),
         false <- same?(plan.repository, run.repository) and number == run.number,
         nil <- RunsReview.corrected_at(group) do
      {:correction, %{repository: plan.repository, number: number}, group.title}
    else
      _ -> nil
    end
  end

  defp same?(one, other), do: String.downcase(one) == String.downcase(other)
end
