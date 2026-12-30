defmodule Koba.Api.Pages.RunsReview do
  @moduledoc "The review of the runs for `Koba.Api.Pages`: what repeats, its cause, and what Koba did."

  alias Koba.Api.Size
  alias Koba.RunsReview
  alias Koba.RunsReview.Usage

  def read(fields) do
    view = RunsReview.view()
    shown = Enum.filter(view.groups, &(fields["state"] in [nil, "all", &1.group.state]))
    shown = Enum.filter(shown, &same?(fields["repository"], &1.group.repository))

    summary = %{
      groups: length(view.groups),
      looked_at: view.looked_at,
      every_minutes: view.minutes,
      tickets_a_day: view.limit,
      tickets_today: view.made_today,
      # Claude Code gives no number for one day, so this limit is a percentage of the limits of one week.
      stops_above_weekly_percent: view.weekly,
      weekly_percent_now: view.weekly_now || "not known",
      uses_no_model_because: view.stop,
      payment: Usage.payment_text(view.usage),
      extra_use: view.usage["extra_use"] || "not known",
      complete_check_works: view.check.works,
      complete_checks_wait: view.check.waits
    }

    paid? = view.usage["payment"] == "API key"

    {:ok, summary,
     [
       {"groups", Size.part(shown, &group(&1, paid?))},
       {"limits", Size.part(view.usage["limits"] || [])}
     ]}
  end

  defp same?(nil, _repository), do: true
  defp same?(name, repository), do: String.downcase(name) == String.downcase(repository)

  # Only an API key pays real dollars. With a subscription, the price of the API is no money of the owner.
  defp group(%{group: group, ticket: ticket}, paid?) do
    %{
      key: group.key,
      kind: group.kind,
      repository: group.repository,
      step: group.step,
      what: group.title,
      proposal: if(group.kind == "simplification", do: List.first(group.data["texts"] || [])),
      state: group.state,
      times: group.count,
      tickets: group.data["tickets"] || [],
      seconds: group.data["seconds"],
      cost_in_usd: if(paid?, do: group.data["cost"]),
      tokens: group.data["tokens"],
      cause: group.cause,
      proof: group.proof,
      sure: group.sure,
      what_koba_did: group.note,
      ticket: ticket,
      first_at: group.first_at,
      last_at: group.last_at
    }
  end
end
