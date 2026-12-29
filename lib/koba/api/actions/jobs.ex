defmodule Koba.Api.Actions.Jobs do
  @moduledoc "The actions of the page Tasks. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.Answer
  alias Koba.{Repo, Tasks, Workspace}
  alias Koba.Tasks.{Alert, Publisher, Watch}

  def read_tickets(_fields), do: run(%{"task" => "read-tickets"})

  def run(%{"task" => id}) do
    with {:ok, task} <- task(id) do
      case Tasks.start(task) do
        {:ok, state} -> {:ok, %{task: id, state: state}}
        {:error, text} -> {:error, "not_done", Answer.clean(text)}
      end
    end
  end

  def stop(%{"task" => id}) do
    with {:ok, task} <- review(id),
         {:ok, run} <- newest(task) do
      case Tasks.stop(run.id) do
        :ok -> {:ok, %{task: id, run: run.id, state: "stopped"}}
        {:error, text} -> {:error, "not_done", text}
      end
    end
  end

  def pause(%{"task" => id, "on" => on?}) do
    with {:ok, task} <- review(id) do
      Tasks.pause(task, on?)
      {:ok, %{task: id, paused: Tasks.paused?(id)}}
    end
  end

  def step(%{"task" => id, "part" => part} = fields) do
    # A dry run is for the same projects as the publication.
    key = if part == "dry-run", do: "publish", else: part

    with {:ok, task} <- review(id),
         {:ok, run} <- newest(task),
         {:ok, items} <- items(run, key, fields["project"]),
         {:ok, items} <- threads(items, key),
         :ok <- confirmed(part, items, fields["confirm"]) do
      case Tasks.start_step(task, run, part, items) do
        {:ok, state} ->
          {:ok, %{task: id, run: run.id, state: state, projects: Enum.map(items, & &1.name)}}

        {:error, text} ->
          {:error, "not_done", Answer.clean(text)}
      end
    end
  end

  defp items(run, key, project) do
    items =
      if project,
        do: Enum.filter(run.items, &(&1.id == project and Tasks.can_run?(&1, key))),
        else: Tasks.left(run, key)

    if items == [], do: {:error, "not_done", "There is no project to run."}, else: {:ok, items}
  end

  defp threads(items, "publish") do
    config = Workspace.config()

    case Enum.filter(items, &Publisher.thread(config, &1.name)) do
      [] -> {:error, "not_done", "None of these projects has a thread in Discord."}
      items -> {:ok, items}
    end
  end

  defp threads(items, _key), do: {:ok, items}

  defp confirmed("publish", items, confirm) when confirm != true do
    names = Enum.map_join(items, ", ", & &1.name)

    {:error, "needs_confirm",
     "This sends a report to Discord for #{names}. Ask the person, and then use confirm."}
  end

  defp confirmed(_part, _items, _confirm), do: :ok

  def unqueue(%{"task" => id}) do
    case Enum.filter(Tasks.queue(), &(&1.task["id"] == id)) do
      [] ->
        {:error, "not_found", "This task does not wait in the queue."}

      jobs ->
        for job <- jobs, do: Tasks.remove(job.number)
        {:ok, %{task: id, removed: length(jobs)}}
    end
  end

  def dismiss(%{"warning" => id}) do
    if Repo.get(Alert, id) do
      Watch.dismiss(id)
      {:ok, %{warning: id, removed: true}}
    else
      {:error, "not_found", "Koba does not know this ID."}
    end
  end

  defp task(id) do
    case Tasks.find(id) do
      nil -> {:error, "not_found", "Koba does not know this task."}
      task -> {:ok, task}
    end
  end

  defp review(id) do
    with {:ok, task} <- task(id) do
      if Tasks.read?(task),
        do: {:error, "not_done", "This is a regular read, and only a review can do this."},
        else: {:ok, task}
    end
  end

  defp newest(task) do
    case Tasks.history(task["id"], 1) do
      {[run | _], _count} -> {:ok, Tasks.get_run(task["id"], run.id)}
      _ -> {:error, "not_found", "This task has no run."}
    end
  end
end
