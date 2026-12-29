defmodule Koba.Work.Notice do
  @moduledoc """
  Tells the owner one time that a run with steps stopped: it needs an answer, it failed, or it is done.
  `Koba.Notices` keeps it. The text never has words of the ticket, because its repository can be private.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Notices, Repo}
  alias Koba.Tasks.Watcher
  alias Koba.Work.{Attempts, Question, Run}

  @doc "`kind` is `:question`, `:failed`, `:done`, or `:open` when a criterion has no proof."
  def stopped(run, kind) do
    # An answer to one of two questions leaves the same stop, and it needs no second notification.
    attempts = length(Attempts.list(run))
    question = Repo.one(from(q in Question, where: q.run_id == ^run.id, select: max(q.id)))
    key = "#{kind}:#{attempts}:#{question}"

    # Two processes can see the same stop, and only one of them changes the row.
    new = from(r in Run, where: r.id == ^run.id and (is_nil(r.told) or r.told != ^key))
    text = text(kind, run)

    # Both or none, so that no stop gets lost when Koba ends here.
    {:ok, notice} =
      Repo.transaction(fn ->
        {count, _} = Repo.update_all(new, set: [told: key])
        if count == 1, do: Notices.stopped(run, kind, text, key)
      end)

    if notice do
      Notices.broadcast()
      tell(run, text, notice)
    end

    :ok
  end

  @doc "Keeps that a step waits, and shows it. `what` is `person`, or `slow` for a slow command."
  def show(run, text, what \\ "person") do
    tell(run, text, Notices.waits(run, text, what))
  end

  # Shows a notification with the repository and the number. The caller does not wait for it.
  defp tell(run, text, notice) do
    title = "Koba: #{run.repository} #{run.number}"

    Task.Supervisor.start_child(Koba.Work.Programs, fn ->
      Watcher.tell(title, text, Notices.path(notice))
    end)
  end

  defp text(:done, _run), do: "All steps are done."

  defp text(:open, run) do
    count =
      case run.left_open do
        nil -> ""
        [_] -> " 1 criterion is open."
        open -> " #{length(open)} criteria are open."
      end

    "All steps ended. The ticket is still open.#{count}"
  end

  defp text(:failed, %{step: nil}), do: "The run stopped with an error."
  defp text(:failed, %{step: step}), do: "Step #{step} stopped with an error."
  defp text(:question, %{step: step}), do: "Step #{step} needs your answer."
end
