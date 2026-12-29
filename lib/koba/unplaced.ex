defmodule Koba.Unplaced do
  @moduledoc """
  The open tickets that are on no page, because no repository has them. See
  `docs/specs/k39-correct-ticket-states.md`.
  """

  alias Koba.{Board, Observer, Repo, Trackers, Workspace}
  alias Koba.Unplaced.Read

  @id 1

  @doc "An error keeps the last good read. Without a key, the page of the tickets already says so."
  def observe(read \\ &Trackers.unplaced/1) do
    case read.(Workspace.config()) do
      {:ok, tickets} ->
        Repo.insert!(%Read{id: @id, read_at: DateTime.utc_now(:second), tickets: tickets},
          on_conflict: {:replace, [:read_at, :tickets]},
          conflict_target: :id
        )

        Observer.broadcast()

      {:error, :no_linear_key} ->
        {:ok, "There is no Linear key"}

      error ->
        error
    end
  end

  @doc """
  The tickets by project, without `shown`, the open tickets that have a repository. `text` is what
  `linear_projects` of a repository needs in the file, or nil without a project.
  """
  def report(shown) do
    read = Repo.get(Read, @id) || %Read{tickets: []}
    numbers = for ticket <- shown, number <- [ticket.number | ticket.aliases], do: number
    numbers = MapSet.new(numbers)

    # The file can be newer than the read.
    listed =
      for entry <- Workspace.config()["repositories"],
          project <- entry["linear_projects"],
          do: project["id"]

    tickets =
      Enum.reject(read.tickets, fn ticket ->
        ticket["project"]["id"] in listed or
          Enum.any?([ticket["number"] | ticket["aliases"]], &(&1 in numbers))
      end)

    groups =
      tickets
      |> Enum.group_by(& &1["project"])
      |> Enum.map(fn {project, tickets} ->
        %{
          project: project,
          text: project && text(project),
          tickets:
            tickets
            |> Enum.map(&%{number: &1["number"], title: &1["title"], url: &1["url"]})
            |> Enum.sort_by(&Board.order(&1.number))
        }
      end)
      |> Enum.sort_by(&{&1.project == nil, -length(&1.tickets), &1.project["name"]})

    in_cycle = Enum.count(tickets, & &1["in_cycle"])
    %{count: length(tickets), in_cycle: in_cycle, groups: groups, read_at: read.read_at}
  end

  defp text(%{"id" => id, "name" => name}),
    do: ~s({"id": #{Jason.encode!(id)}, "name": #{Jason.encode!(name)}})
end
