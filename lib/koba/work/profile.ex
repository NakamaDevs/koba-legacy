defmodule Koba.Work.Profile do
  @moduledoc "Validate a profile or an explicit list of profiles. See K70."
  alias Koba.Work.Models

  @adapters [
    {"claude-code", "Claude Code"},
    {"codex", "Codex"},
    {"antigravity", "Antigravity"},
    {"cursor", "Cursor"},
    {"pi-durable", "Pi Durable"}
  ]
  @accounts ~w(default work personal)
  @actions ~w(claude fix inspect)
  @fields ~w(id adapter account node models actions reserve resume)

  def adapters, do: @adapters
  def accounts, do: @accounts
  def actions, do: @actions
  def models("claude-code"), do: Models.names()
  def models(_), do: ["default"]

  @billing ~w(subscription paid)

  def billing, do: @billing

  @doc "If the profile uses a key that has a price for each token, and not a subscription."
  def paid?(profile), do: profile["billing"] == "paid"

  def validate(attrs, nodes) when is_map(attrs) do
    # A profile from before K101 has no billing, and it used the subscription.
    attrs = Map.put_new(attrs, "billing", "subscription")

    with true <- Enum.sort(Map.keys(attrs)) == Enum.sort(["billing" | @fields]),
         true <- attrs["billing"] in @billing,
         true <- is_binary(attrs["id"]) and attrs["id"] =~ ~r/\A[a-z][a-z0-9-]{0,31}\z/,
         true <- List.keymember?(@adapters, attrs["adapter"], 0),
         true <- attrs["account"] in @accounts,
         true <- attrs["node"] in nodes,
         true <- choices?(attrs["models"], models(attrs["adapter"])),
         true <- choices?(attrs["actions"], @actions),
         true <- attrs["resume"] in ~w(same never),
         {:ok, cents} <- amount(attrs["reserve"]) do
      {:ok, Map.put(attrs, "reserve", cents)}
    else
      _ -> {:error, "Check the profile ID, node, account, models, actions and reserve."}
    end
  end

  def validate(_, _), do: {:error, "Use a profile with known fields."}

  def policy(%{"ids" => ids, "budget" => value} = attrs, allowed) when map_size(attrs) == 2 do
    with true <- choices?(ids, allowed),
         {:ok, cents} <- amount(value) do
      {:ok, %{"ids" => ids, "budget" => cents}}
    else
      _ -> {:error, "Select permitted profiles and a ticket budget in cents."}
    end
  end

  def policy(_, _), do: {:error, "Choose profiles and a budget."}

  defp choices?(values, allowed) do
    is_list(values) and values != [] and Enum.uniq(values) == values and
      Enum.all?(values, &(&1 in allowed))
  end

  defp amount(value) when is_binary(value) and byte_size(value) <= 7 do
    case Integer.parse(value) do
      {cents, ""} when cents in 1..1_000_000 -> {:ok, cents}
      _ -> :error
    end
  end

  defp amount(_), do: :error
end
