defmodule Koba.Api.Pages.Trials do
  @moduledoc """
  What a program reads of the pages Comparisons and Simulator. A comparison has its correctness first and no
  winner, and the answer has no patch and no output of a trial. The simulator has only invented data. See
  `Koba.Sandbox.Comparisons` and `Koba.Simulator`.
  """

  alias Koba.Api.Size
  alias Koba.Sandbox.Comparisons
  alias Koba.Simulator
  alias Koba.Simulator.World

  @text 300

  def comparisons(_fields) do
    rows = if Koba.ServerMode.on?(), do: [], else: Comparisons.list()

    {:ok,
     %{
       comparisons: length(rows),
       working: Enum.count(rows, &Comparisons.working?/1),
       rule: "Koba never selects a winner. The owner does."
     }, [{"comparisons", Size.part(rows, &comparison/1)}]}
  end

  defp comparison(row) do
    about =
      row
      |> Map.take(~w(id repository ticket engine task state message selected)a)
      |> Map.merge(%{
        working: Comparisons.working?(row),
        synthetic: row.engine == "synthetic",
        started_at: row.started_at,
        cleaned_at: row.cleaned_at,
        recovered_bytes: row.recovered_bytes,
        kept_folders: length(row.retained)
      })

    case Comparisons.report(row) do
      {:ok, plan, report} ->
        Map.merge(about, %{
          verdict: report.reason,
          trials: length(plan.trials),
          trials_with_a_result: length(report.rows),
          candidates: Enum.map(report.summaries, &candidate/1)
        })

      _ ->
        Map.merge(about, %{verdict: nil, trials: 0, trials_with_a_result: 0, candidates: []})
    end
  end

  defp candidate(summary) do
    %{
      id: summary.candidate.id,
      passed: summary.passed,
      trials: summary.trials,
      measurements:
        Map.new(summary.measurements, fn
          {name, %{median: _} = value} -> {name, Map.take(value, [:median, :min, :max])}
          {name, _} -> {name, "not known"}
        end)
    }
  end

  def simulator(_fields) do
    if Simulator.on?() and Process.whereis(World) != nil do
      state = Simulator.state()
      issues = for {_, repository} <- Enum.sort(state["github"]["repositories"]), do: repository

      {:ok,
       %{
         on: true,
         viewer: state["viewer"],
         writes: length(state["writes"]),
         requests_without_an_answer: length(state["unknown"]),
         linear_workspace: state["linear"]["workspace"],
         linear_projects: Enum.map(state["linear"]["projects"], & &1["name"])
       },
       [
         {"writes",
          Size.part(state["writes"], fn write ->
            write
            |> Map.take(~w(at service action target))
            |> Map.put("detail", short(write["detail"]))
          end)},
         {"unknown",
          Size.part(state["unknown"], fn entry ->
            entry |> Map.take(~w(at service)) |> Map.put("text", short(entry["text"]))
          end)},
         {"github", Size.part(issues, &repository/1)},
         {"linear",
          Size.part(state["linear"]["issues"], fn issue ->
            %{
              identifier: issue["identifier"],
              title: issue["title"],
              state: linear_state(state["linear"], issue),
              assignee: issue["assignee"],
              comments: length(issue["comments"])
            }
          end)},
         {"messages",
          Size.part(state["messages"], fn message ->
            message
            |> Map.take(~w(at destination))
            |> Map.put("content", short(message["content"]))
          end)}
       ]}
    else
      {:ok, %{on: false},
       for(name <- ~w(writes unknown github linear messages), do: {name, Size.part([])})}
    end
  end

  defp repository(repository) do
    %{
      name: repository["name"],
      releases: Enum.map(repository["releases"], & &1["tag"]),
      issues:
        for issue <- repository["issues"] do
          %{
            number: issue["number"],
            title: issue["title"],
            state: String.downcase(issue["state"]),
            status: get_in(issue, ["board", "status"]),
            assignees: issue["assignees"],
            comments: length(issue["comments"]),
            agent: issue["scenario"]
          }
        end,
      pulls:
        for pull <- repository["pulls"] do
          %{
            number: pull["number"],
            title: pull["title"],
            state: String.downcase(pull["state"]),
            author: pull["author"],
            checks: pull["checks"]
          }
        end
    }
  end

  defp linear_state(linear, issue) do
    linear["teams"]
    |> Enum.flat_map(& &1["states"])
    |> Enum.find(%{"name" => nil}, &(&1["id"] == issue["state"]))
    |> Map.fetch!("name")
  end

  defp short(nil), do: nil
  defp short(text) when is_binary(text), do: String.slice(text, 0, @text)
  defp short(other), do: other |> Jason.encode!() |> String.slice(0, @text)
end
