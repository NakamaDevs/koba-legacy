defmodule Koba.Api.Actions.Releases do
  @moduledoc """
  The actions of the release tasks of the queue. See `docs/specs/k86-release-in-the-queue.md` and
  `docs/specs/k84-act-through-mcp.md`.
  """

  alias Koba.{Observer, Releases, ReleaseHistory}
  alias Koba.Delivery.{Quality, Targets}
  alias Koba.Releases.Task
  alias Koba.Work.Queue

  def add(%{"repository" => repository} = fields) do
    name = name(repository)

    if fields["confirm"] == true do
      case Releases.add(name, %{"due" => fields["due"]}) do
        {:ok, line} -> {:ok, Map.merge(state(name), %{added: true, due: line.due})}
        {:error, text} -> {:error, "not_done", text}
      end
    else
      confirm(
        "This adds a release of #{name} to the queue. Koba then checks, builds, and publishes the " <>
          "finished work, and updates the version on this computer. The release is public."
      )
    end
  end

  def move(%{"repository" => repository, "to" => to}),
    do: waiting(repository, &Queue.move(&1.line_id, String.to_existing_atom(to)))

  def due(%{"repository" => repository, "due" => due}),
    do: waiting(repository, &Queue.due(&1.line_id, due))

  def again(%{"repository" => repository} = fields) do
    name = name(repository)

    case Enum.find(Releases.of_repository(name), &(&1.state == "failed")) do
      nil ->
        {:error, "not_found", "This repository has no release that failed."}

      task ->
        if fields["confirm"] == true,
          do: done(name, Releases.again(task.line_id)),
          else:
            confirm(
              "This goes on with the part #{Task.title(Task.next(task))} of the release of #{name}."
            )
    end
  end

  def remove(%{"repository" => repository}) do
    name = name(repository)

    case Enum.find(Releases.of_repository(name), &(&1.state in ~w(waits failed))) do
      nil -> {:error, "not_found", "This repository has no release that waits or failed."}
      task -> done(name, Releases.remove(task.line_id))
    end
  end

  def automatic_off(%{"repository" => repository}) do
    name = name(repository)
    :ok = Releases.automatic(name, false)
    {:ok, state(name)}
  end

  @doc "Reads the releases of the repositories again, for the page Releases."
  def read(_fields) do
    ReleaseHistory.Poller.read()
    {:ok, %{state: "reads"}}
  end

  @doc "Starts the demo video of one release (#41). A small session of Claude writes the scenes, so it costs money."
  def demo_make(%{"repository" => repository, "version" => version} = fields) do
    case Koba.Demo.make(name(repository), version, fields["size"] || "1:1") do
      {:ok, video} -> {:ok, Koba.Demo.view(video)}
      {:error, text} -> {:error, "not_done", text}
    end
  end

  @doc "Asks one destination of a ticket again, and no other one."
  def target_again(%{"repository" => repository, "number" => number, "target" => target}) do
    case Targets.again(name(repository), number, target) do
      {:ok, row} -> {:ok, row}
      {:error, text} -> {:error, "not_done", text}
    end
  end

  @doc "Saves a fault that came after a release, with the ticket that caused it when the person knows it."
  def fault(%{"repository" => repository, "text" => text} = fields) do
    case Quality.add_fault(%{
           "repository" => name(repository),
           "text" => text,
           "version" => fields["version"],
           "cause" => fields["cause"],
           "number" => fields["number"]
         }) do
      {:ok, fault} -> {:ok, %{fault: fault.id, cause: fault.cause || "not known"}}
      {:error, text} -> {:error, "not_done", text}
    end
  end

  defp waiting(repository, work) do
    name = name(repository)

    case Enum.find(Releases.of_repository(name), &(&1.state == "waits")) do
      nil -> {:error, "not_found", "No release of this repository waits in the queue now."}
      task -> done(name, work.(task))
    end
  end

  defp done(name, :ok), do: {:ok, state(name)}
  defp done(_name, {:error, text}) when is_binary(text), do: {:error, "not_done", text}
  defp done(_name, _other), do: {:error, "not_done", "Koba could not change this release."}

  defp confirm(text),
    do: {:error, "needs_confirm", text <> " Ask the person, and then use confirm."}

  # The name as Koba knows it. A repository without tickets can still have a release.
  defp name(repository), do: Observer.known(repository) || repository

  defp state(name) do
    %{
      repository: name,
      automatic: Releases.automatic?(name),
      releases: for(task <- Enum.take(Releases.of_repository(name), 5), do: about(task))
    }
  end

  @doc "A release task for a program: its state, and each part with its state and time."
  def about(task) do
    %{
      id: task.id,
      repository: task.repository,
      state: task.state,
      automatic: task.automatic,
      version: task.version,
      commit: task.commit,
      text: Releases.text(task),
      added_at: task.added_at,
      started_at: task.started_at,
      finished_at: task.finished_at,
      parts:
        for part <- Task.parts() do
          data = task.parts[part] || %{}

          %{
            name: part,
            title: Task.title(part),
            state: Task.state(task, part),
            started_at: data["started_at"],
            finished_at: data["finished_at"],
            text: data["text"]
          }
        end
    }
  end
end
