defmodule Koba.Api.Pages.Releases do
  @moduledoc """
  What a program reads of the page Releases: the release tasks of the queue, the releases with their tickets, the
  work that waits for a release, and the weeks of the quality. See `docs/specs/k52-read-everything-through-mcp.md`.
  """

  alias Koba.Api.Actions
  alias Koba.Api.Size
  alias Koba.Delivery.Quality
  alias Koba.{ReleaseHistory, Releases}

  def releases(fields) do
    filters = Map.take(fields, ~w(repository))
    rows = ReleaseHistory.list(filters)
    waits = ReleaseHistory.waiting(filters)
    weeks = Quality.weeks()
    server? = Koba.ServerMode.on?()

    tasks =
      for task <- if(server?, do: [], else: Releases.recent()),
          filters["repository"] in [nil, task.repository],
          do: task

    settings = if server?, do: %{}, else: Releases.settings()

    summary = %{
      releases: length(rows),
      repositories: rows |> Enum.map(& &1.repository) |> Enum.uniq() |> length(),
      waits_for_a_release: waits |> Enum.map(&length(&1.tickets)) |> Enum.sum(),
      incomplete_reads: Enum.count(rows, &(&1.incomplete != [])),
      read_at: ReleaseHistory.read_at(),
      automatic:
        for(
          {name, %{automatic: true} = setting} <- settings,
          do: %{repository: name, problem: setting.problem}
        ),
      proposal: Quality.proposal(weeks)
    }

    {:ok, summary,
     [
       {"tasks", Size.part(tasks, &Actions.Releases.about/1)},
       {"releases", Size.part(rows, &release/1)},
       # The demo videos of the releases, with the checks of each one (#41).
       {"demo_videos",
        Size.part(
          if(server?, do: [], else: Koba.Demo.list(filters["repository"])),
          &Koba.Demo.view/1
        )},
       {"waits", Size.part(waits, &release/1)},
       {"weeks",
        Size.part(weeks, fn week ->
          %{
            week: week.week,
            waited_seconds: week.waited || "no data",
            tickets_that_waited: week.tickets,
            faults: week.faults || "no data",
            reverts: week.reverts || "no data",
            releases: week.releases
          }
        end)},
       {"faults",
        Size.part(Quality.faults(), fn fault ->
          %{
            id: fault.id,
            repository: fault.repository,
            version: fault.version,
            text: fault.text,
            cause: fault.cause || "not known",
            source: fault.source,
            found_at: fault.found_at
          }
        end)}
     ]}
  end

  defp release(row) do
    %{
      repository: row.repository,
      tag: row.tag,
      name: row.name,
      url: row.url,
      source: row.source,
      commit: row.commit,
      previous: row.previous,
      published_at: row.published_at,
      day: row.published_at && ReleaseHistory.local_date(row.published_at),
      tickets: row.tickets,
      pull_requests: row.pulls,
      no_ticket: row.other,
      incomplete_read: row.incomplete
    }
  end

  @doc "The first release of a ticket, for the page of the ticket."
  def first(repository, number) do
    case ReleaseHistory.first(repository, number) do
      {:released, release} ->
        %{
          state: "released",
          tag: release.tag,
          url: release.url,
          published_at: release.published_at
        }

      state ->
        %{state: to_string(state)}
    end
  end
end
