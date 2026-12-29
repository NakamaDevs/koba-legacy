defmodule Koba.Work.ProfileEvidence do
  @moduledoc "Recent Koba results, without prompts, credentials or command output."
  import Ecto.Query, only: [from: 2]

  alias Koba.Repo
  alias Koba.Work.{Attempt, Models, Run}

  @hours 24

  def read(node, now \\ DateTime.utc_now(:second))
  def read("local", now), do: observed(nil, now)
  def read("rex:" <> server, now), do: observed(server, now)
  def read(_, _), do: %{}

  defp observed(server, now) do
    since = DateTime.add(now, -@hours, :hour)
    names = Models.names()

    query =
      from a in Attempt,
        join: r in Run,
        on: a.run_id == r.id,
        where: a.kind in ["claude", "fix"] and a.asked_model in ^names,
        where: a.finished_at >= ^since and a.finished_at <= ^now,
        distinct: a.asked_model,
        order_by: [a.asked_model, desc: a.finished_at, desc: a.id],
        select: %{
          alias: a.asked_model,
          name: a.model,
          state: a.state,
          at: a.finished_at,
          denied:
            fragment(
              "EXISTS (SELECT 1 FROM unnest(?) AS item WHERE item->>'event' = 'result' AND item->>'error' IN ('authentication_failed', 'oauth_org_not_allowed', 'account_on_hold', 'billing_error', 'model_not_found', 'cloud_credential_error'))",
              a.events
            )
        }

    query =
      if is_nil(server),
        do: from([a, r] in query, where: is_nil(r.server)),
        else: from([a, r] in query, where: r.server == ^server and r.place == "rex")

    Map.new(Repo.all(query), fn result ->
      {result.alias, %{status: status(result), at: result.at}}
    end)
  end

  defp status(%{denied: true}), do: :missing_access

  defp status(%{state: state, alias: alias_name, name: name})
       when state in ["done", "nothing_to_do", "changes_needed"] and is_binary(name) do
    if name == alias_name or String.starts_with?(name, "claude-#{alias_name}-"),
      do: :cli,
      else: :unknown
  end

  defp status(_), do: :unknown
end
