defmodule Koba.Mado.Talk do
  @moduledoc """
  The history of one conversation, in its order: what the database has of it, and what its run or its plan
  did since. The steps and the questions come from the run itself, so they are the real ones.
  See `docs/specs/k102-mado-a2ui.md`.
  """

  alias Koba.Mado.Timeline
  alias Koba.Planner.Plan
  alias Koba.{Repo, Work}
  alias Koba.Work.{Questions, StepsList}

  @who %{
    "words" => "You",
    "proposal" => "Koba proposes",
    "candidates" => "Koba asks",
    "question" => "Koba asks",
    "press" => "You pressed",
    "result" => "Koba did",
    "refused" => "Koba refused",
    "end" => "End"
  }

  @doc """
  Gives `lines` (each with `at`, `who`, `text`), the `run` with its `step` and `phase`, the `plan`, and
  `ended`: the text of the end when the work is at its end, or nil.
  """
  def story(conversation) do
    run = run(conversation)
    plan = conversation.plan_id && Plan |> Repo.get(conversation.plan_id) |> Repo.preload(:items)

    own =
      for entry <- conversation.entries,
          do: %{at: entry.at, who: @who[entry.kind] || entry.kind, text: entry.text}

    lines =
      Enum.sort_by(
        own ++ of_run(run, conversation.created_at),
        &DateTime.to_unix(&1.at, :microsecond)
      )

    %{
      lines: lines,
      run: run,
      step: run && run.step && {run.step, StepsList.title(run, run.step)},
      phase:
        run && run |> Work.phase(Questions.open(run)) |> to_string() |> String.replace("_", " "),
      plan: plan,
      ended: ended(run, plan)
    }
  end

  # The run that the action gave, or the first run of the ticket that started after the first words.
  defp run(%{run_id: "" <> id}), do: Work.get(id)

  defp run(%{repository: "" <> repository, number: "" <> number, created_at: created}) do
    repository
    |> Work.runs(number)
    |> Enum.filter(&(DateTime.diff(&1.started_at, created, :second) >= -1))
    |> List.first()
  end

  defp run(_conversation), do: nil

  defp of_run(nil, _since), do: []

  defp of_run(run, since) do
    steps =
      for entry <- Timeline.of_run(run),
          do: %{at: entry.at, who: entry.kind, text: entry.line}

    questions =
      for question <- Questions.all(run), line <- of_question(question), do: line

    Enum.filter(steps ++ questions, &(DateTime.diff(&1.at, since, :second) >= -1))
  end

  defp of_question(question) do
    answered =
      cond do
        question.closed_at == nil -> nil
        question.closed_by in ~w(answer api) -> {"You answered", question.answer}
        true -> {"Question closed", question.answer || question.closed_by}
      end

    [
      question.asked_at &&
        %{at: question.asked_at, who: "The agent asks", text: question.parts["question"]},
      answered && %{at: question.closed_at, who: elem(answered, 0), text: elem(answered, 1)}
    ]
    |> Enum.filter(& &1)
  end

  defp ended(%{finished_at: %DateTime{}} = run, _plan), do: "The run ended: #{run.state}."

  defp ended(_run, %{state: "ready"} = plan) do
    count = Enum.count(plan.items, &(&1.state == "draft"))
    "Koba wrote #{count} drafts. The page Plan of Koba has them. #{plan.message}"
  end

  defp ended(_run, %{state: "failed"} = plan), do: "The plan failed. #{plan.message}"
  defp ended(_run, _plan), do: nil
end
