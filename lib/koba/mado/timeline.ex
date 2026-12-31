defmodule Koba.Mado.Timeline do
  @moduledoc """
  What occurred in Koba, the newest first, for the region `timeline` of the interface Mado. Each entry comes
  from a function that a page of Koba also uses: the questions of Home, the runs and their steps of
  "Queue & runs", the drafts of Plan, the releases of Releases, and the open notifications.
  See `docs/specs/k102-mado-a2ui.md`.

  An entry has `key`, `at`, `repository`, `number`, `line`, `kind`, and `question` for a question that waits.
  """

  alias Koba.Api.Answer
  alias Koba.{Notices, Planner, Work}
  alias Koba.Work.{Attempts, StepsList}

  @runs 15
  @notices 50
  @releases 15
  @ended ~w(stopped failed interrupted)

  @doc "The releases change seldom, and the list is long. So the caller keeps them between two reads."
  def releases, do: Enum.take(Koba.ReleaseHistory.list(), @releases)

  @doc """
  All entries, the newest first. A question without a time waits now, so it is first. `more` has the entries
  of the caller, such as the results of the conversations.
  """
  def entries(releases, questions \\ Answer.questions().questions, more \\ []) do
    now = DateTime.utc_now()

    (questions(questions) ++ runs() ++ drafts() ++ released(releases) ++ notices() ++ more)
    |> Enum.sort_by(&order(&1, now), :desc)
  end

  defp order(%{at: %DateTime{} = at}, _now), do: DateTime.to_unix(at, :microsecond)
  defp order(%{question: _}, now), do: DateTime.to_unix(now, :microsecond)
  defp order(_entry, _now), do: 0

  defp questions(questions) do
    for {question, index} <- Enum.with_index(questions) do
      %{
        key: "q#{question.id || "t#{index}"}",
        at: question.asked_at,
        repository: question.repository,
        number: question.number,
        line: question.question,
        kind: "Question",
        question: question
      }
    end
  end

  defp runs do
    for run <- Work.last(@runs), entry <- of_run(run), do: entry
  end

  @doc "The steps of a run that started or ended, and its end when it stopped or failed."
  def of_run(run) do
    steps =
      for attempt <- Attempts.list(run), entry <- of_attempt(run, attempt), do: entry

    ended =
      if run.finished_at && run.state in @ended do
        text = if run.state == "failed", do: "The run failed", else: "The run stopped"
        kind = if run.state == "failed", do: "Run failed", else: "Run stopped"
        [entry("r#{run.id}", run.finished_at, run, "#{text}. #{run.message}", kind)]
      else
        []
      end

    steps ++ ended
  end

  defp of_attempt(run, attempt) do
    name = "Step #{attempt.step}, #{StepsList.title(run, attempt.step)}"

    [
      attempt.started_at &&
        entry("a#{attempt.id}s", attempt.started_at, run, "#{name}: started", "Step started"),
      attempt.finished_at &&
        entry(
          "a#{attempt.id}e",
          attempt.finished_at,
          run,
          "#{name}: #{String.replace(attempt.state, "_", " ")}",
          "Step ended"
        )
    ]
    |> Enum.filter(& &1)
  end

  defp entry(key, at, run, line, kind) do
    %{
      key: key,
      at: at,
      repository: run.repository,
      number: Answer.number(run.number),
      line: line,
      kind: kind
    }
  end

  defp drafts do
    for plan <- Planner.plans([], 10), item <- plan.items, item.state == "draft" do
      %{
        key: "d#{item.id}",
        at: plan.created_at,
        repository: plan.repository,
        number: nil,
        line: item.title,
        kind: "Draft"
      }
    end
  end

  defp released(releases) do
    for release <- releases do
      %{
        key: "v#{release.id}",
        at: release.published_at,
        repository: release.repository,
        number: nil,
        line: Enum.join(Enum.uniq(Enum.filter([release.tag, release.name], & &1)), " "),
        kind: "Release"
      }
    end
  end

  defp notices do
    for notice <- Notices.open(@notices) do
      %{
        key: "n#{notice.id}",
        at: notice.last_at,
        repository: notice.repository,
        number: notice.number && Answer.number(notice.number),
        line: Enum.join(Enum.filter([notice.title, notice.text], &(&1 not in [nil, ""])), ". "),
        kind: "Notification"
      }
    end
  end
end
