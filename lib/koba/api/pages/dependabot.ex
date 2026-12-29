defmodule Koba.Api.Pages.Dependabot do
  @moduledoc "The Dependabot tasks and their newest result for `Koba.Api.Pages`. It only reads."

  alias Koba.Api.Size
  alias Koba.{Dependabot, Tasks}

  def task(%{"id" => id}) do
    case Dependabot.find(id) do
      nil ->
        {:error, :not_found}

      task ->
        view = Dependabot.view(id)
        result = (view && view.result) || %{}

        summary = %{
          id: id,
          name: task["name"],
          repository: task["repository"],
          schedule: Tasks.schedule_text(task),
          dry_run_entry: task["dry_run"],
          run: view && view.run.id,
          run_state: view && view.run.state,
          dry_run: result["dry_run"],
          branch: result["branch"],
          delivery: result["delivery"],
          delivery_error: result["delivery_error"],
          pull_request: result["pull_request"],
          report: result["report"]
        }

        {:ok, summary,
         [{"tasks", Size.part([])}, {"updates", Size.part(result["updates"] || [], &update/1)}]}
    end
  end

  def task(_fields) do
    tasks =
      for task <- Dependabot.tasks(),
          do: %{id: task["id"], name: task["name"], repository: task["repository"]}

    {:ok, %{tasks: length(tasks)}, [{"tasks", Size.part(tasks)}, {"updates", Size.part([])}]}
  end

  defp update(update),
    do:
      Map.take(
        update,
        ~w(number url package from to ecosystem security major advisory state reason)
      )
end
