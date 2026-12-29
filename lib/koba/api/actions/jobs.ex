defmodule Koba.Api.Actions.Jobs do
  @moduledoc "The actions of the page Tasks. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.Answer
  alias Koba.{Repo, Tasks, Workspace}
  alias Koba.Planner.Source
  alias Koba.Tasks.{Alert, Fix, Publisher, Watch}

  def read_tickets(_fields), do: run(%{"task" => "read-tickets"})

  def run(%{"task" => id}) do
    with {:ok, task} <- task(id),
         :ok <- not_of_the_owner(task) do
      case Tasks.start(task) do
        {:ok, state} -> {:ok, %{task: id, state: state}}
        {:error, text} -> {:error, "not_done", Answer.clean(text)}
      end
    end
  end

  def review_now(%{"repository" => repository}) do
    case Tasks.review_now(repository) do
      {:ok, state} -> {:ok, %{repository: repository, state: state}}
      {:error, text} -> {:error, "not_done", Answer.clean(text)}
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

  @doc "Makes the ticket of a finding, and adds it to the queue of tickets."
  def fix(%{"finding" => id} = fields), do: Fix.run(id, fields["repository"])

  def draft(%{"finding" => id} = fields) do
    with {:ok, plan, new} <- Fix.draft_only(id, fields["repository"]),
         do: {:ok, drafted(plan, new)}
  end

  def notice_draft(%{"notification" => id} = fields) do
    with %{} = notice <-
           Koba.Notices.get(id) || {:error, "not_found", "Koba does not know this ID."},
         {:ok, plan, new} <- Source.draft(Source.of_notice(notice), fields["repository"]) do
      {:ok, drafted(plan, new)}
    else
      {:error, text} -> {:error, "not_done", text}
      error -> error
    end
  end

  # The page Slow delivery does the same with its button (#54).
  def slow_draft(%{"slow_finding" => key}) do
    with %{} = finding <-
           Enum.find(Koba.Delivery.Slow.report().findings, &(&1.key == key)) ||
             {:error, "not_found", "Koba does not know this finding. Read the page slow again."},
         :ok <- Koba.Delivery.Slow.safe?(finding.correction),
         {:ok, plan, new} <- Source.draft(Koba.Delivery.Slow.source(finding)) do
      {:ok, drafted(plan, new)}
    else
      {:error, text} -> {:error, "not_done", text}
      error -> error
    end
  end

  defp drafted(plan, new) do
    item = Source.item(plan)

    %{
      plan: plan.id,
      item: item && item.id,
      repository: plan.repository,
      new: new == :new,
      state: item && item.state,
      number: item && item.number
    }
  end

  # Only a person starts a task that has the sign-ins of the owner. See `Koba.Tasks.Owner`.
  defp not_of_the_owner(task) do
    if task["kind"] == "owner",
      do:
        {:error, "only_page",
         "This task runs with the sign-ins of the owner. Only a person can start it, on the page."},
      else: :ok
  end

  defp task(id) do
    case Tasks.find(id) do
      nil -> {:error, "not_found", "Koba does not know this task."}
      task -> {:ok, task}
    end
  end

  defp review(id) do
    with {:ok, task} <- task(id) do
      cond do
        Tasks.read?(task) ->
          {:error, "not_done", "This is a regular read, and only a review can do this."}

        task["kind"] == "owner" ->
          not_of_the_owner(task)

        true ->
          {:ok, task}
      end
    end
  end

  defp newest(task) do
    case Tasks.history(task["id"], 1) do
      {[run | _], _count} -> {:ok, Tasks.get_run(task["id"], run.id)}
      _ -> {:error, "not_found", "This task has no run."}
    end
  end
end
