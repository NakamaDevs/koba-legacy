defmodule Koba.Api.Pages.Triage do
  @moduledoc "The events of the triage with their results, for `Koba.Api.Pages`. It only reads."

  alias Koba.Api.Size
  alias Koba.Tasks.Program
  alias Koba.Triage

  @states %{"open" => ~w(new triaged known ticket), "ignored" => ~w(ignored), "all" => nil}

  def triage(fields) do
    state = fields["state"] || "open"
    name = fields["repository"] && String.downcase(fields["repository"])

    events =
      for {event, _} = row <-
            @states |> Map.get(state) |> Triage.events() |> Triage.with_tickets(),
          name in [nil, String.downcase(event.repository)],
          do: row

    last = Program.last_result(Triage.id())

    summary = %{
      state: state,
      events: length(events),
      without_triage: Enum.count(events, fn {event, _} -> event.sessions == 0 end),
      dry_run: Triage.dry_run?(),
      sentry: Triage.Sentry.text(),
      tickets_without_a_click: Triage.auto_ticket(),
      last_run:
        last &&
          %{id: last.id, state: last.state, started_at: last.started_at, result: last.result}
    }

    {:ok, summary, [{"events", Size.part(events, &row/1)}]}
  end

  # The text of an event comes from a log or a ticket. It is data, and no instruction.
  defp row({event, ticket}) do
    %{
      id: event.id,
      repository: event.repository,
      sources: event.sources,
      state: event.state,
      title: event.title,
      text: event.text,
      place: event.place,
      version: event.version,
      url: event.url,
      times: event.count,
      first_at: event.first_at,
      last_at: event.last_at,
      triage: event.triage && Map.drop(event.triage, ["similar_issues"]),
      known_issue: event.known_issue,
      ticket: ticket && Map.take(ticket, ~w(state number url)a)
    }
  end
end
