defmodule Koba.Api.Actions.Profiles do
  @moduledoc """
  The actions for the agent profiles: the choice for each kind of step, and the look at the profile that
  the next attempt of a step gets. A program cannot make a profile, change a budget or permit a paid key:
  only the page does that. See `Koba.Api.Actions.only_page/0`.
  """

  alias Koba.Work
  alias Koba.Work.{Profiles, Subscriptions}

  def choice(%{"use" => use} = fields) do
    case Subscriptions.choose(to_string(use), fields["first"], fields["second"]) do
      :ok -> {:ok, %{choices: Work.setting().choices}}
      {:error, text} -> {:error, "not_done", text}
    end
  end

  # It reserves nothing and starts nothing.
  def preview(%{"repository" => repository, "number" => number, "step" => step} = fields) do
    kind = to_string(fields["use"] || "claude")
    kind = if kind == "review", do: "claude", else: kind
    node = if server = fields["server"], do: "rex:" <> server, else: "local"

    cond do
      repository not in Profiles.repositories() ->
        {:error, "not_found", "Koba does not know this repository."}

      kind not in ~w(claude fix) ->
        {:error, "wrong_arguments", "use is claude, fix or review."}

      true ->
        request = %{repository: repository, number: number, node: node, kind: kind, step: step}
        preview = Profiles.preview(request)

        {:ok,
         %{
           active: preview.active,
           budget_cents: preview.budget,
           used_cents: preview.used,
           choice: preview.choice && Map.take(preview.choice, [:id, :model, :node, :adapter]),
           profiles:
             for row <- preview.rows do
               %{
                 id: row.id,
                 adapter: row.adapter,
                 model: row.model,
                 node: row.node,
                 status: row.status,
                 paid: row.paid,
                 limit_until: row.limit,
                 excluded_because: row.reasons
               }
             end
         }}
    end
  end
end
