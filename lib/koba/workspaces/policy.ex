defmodule Koba.Workspaces.Policy do
  @moduledoc """
  The rules of the workspace of a run, at the settings version that the run started with: the budget for one
  ticket and the model. A later change of the workspace does not move a run that works. A run from before
  K122, or of a workspace without a registry, has no such rules.
  """

  alias Koba.Work.Models
  alias Koba.Workspaces.Registry

  @doc "The saved rules for this run, or nil."
  def of(%{workspace_id: id, workspace_version: version})
      when is_binary(id) and is_binary(version) do
    root = Application.fetch_env!(:koba, :workspace)

    with {:ok, registry} <- Registry.load(Registry.path(root)),
         %{} = workspace <- Enum.find(registry["workspaces"], &(&1["id"] == id)),
         %{"policy" => %{} = policy} <- workspace["versions"][version] do
      policy
    else
      _ -> nil
    end
  end

  def of(_run), do: nil

  @doc "The highest cost of one ticket in dollars, or nil for no limit of the workspace."
  def budget(run) do
    case of(run) do
      %{"budget" => budget} when is_number(budget) -> budget / 1
      _ -> nil
    end
  end

  @doc "The model of the workspace for a step that has no model of its own, or nil."
  def model(run) do
    case of(run) do
      %{"model" => model} when is_binary(model) -> if model in Models.names(), do: model
      _ -> nil
    end
  end

  @doc "Why the budget of the workspace stops one more model attempt, or nil. `attempts` are of this run."
  def refusal(run, attempts) do
    spent = attempts |> Enum.map(&(&1.cost || 0.0)) |> Enum.sum()

    case budget(run) do
      nil ->
        nil

      budget when spent >= budget ->
        "The budget of the workspace for one ticket is $#{money(budget)}, and this ticket used " <>
          "$#{money(spent)} at API prices. Change the budget of the workspace, or do the rest by hand."

      _ ->
        nil
    end
  end

  defp money(value), do: :erlang.float_to_binary(value / 1, decimals: 2)
end
