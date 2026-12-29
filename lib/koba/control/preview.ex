defmodule Koba.Control.Preview do
  @moduledoc """
  Check a proposed control against a workspace snapshot. See K73.

  This is a local preview. It does not authenticate a person or node and cannot execute an action.
  """
  alias Koba.Workspaces.Registry
  @fields ~w(workspace_id version node repository number action)a
  @actions ~w(read work push merge release deploy)

  @doc "The actions that a preview can check, from the least to the most effect."
  def actions, do: @actions

  @doc "Return the policy result for an exact workspace, revision, repository, ticket and node."
  def check(registry, request) when is_map(request) and not is_struct(request) do
    with true <- Enum.sort(Map.keys(request)) == Enum.sort(@fields),
         true <-
           Enum.all?(@fields, &(is_binary(request[&1]) and byte_size(request[&1]) in 1..256)),
         true <- request.action in @actions,
         {:ok, snapshot} <- Registry.pin(registry, request.workspace_id),
         true <- snapshot.version == request.version || {:error, :stale},
         {:ok, ticket} <-
           Registry.ticket(registry, request.workspace_id, request.repository, request.number),
         {:ok, workspace} <- Registry.revision(registry, request.workspace_id),
         %{} = repository <-
           Enum.find(
             snapshot.repositories,
             &(String.downcase(&1["repository"]) == String.downcase(ticket.repository))
           ),
         true <-
           Enum.any?(
             snapshot.roots,
             &(&1["name"] == repository["root"] and &1["node"] == request.node)
           ) || {:error, :node} do
      denied_by =
        cond do
          request.action not in snapshot.policy["allowed_actions"] -> "policy"
          request.action != "read" and workspace.role not in ~w(owner editor) -> "role"
          true -> nil
        end

      {:ok,
       %{
         workspace_id: request.workspace_id,
         version: snapshot.version,
         node: request.node,
         repository: ticket.repository,
         number: ticket.number,
         action: request.action,
         policy_allows: is_nil(denied_by),
         denied_by: denied_by,
         executable: false,
         authentication: "not_checked"
       }}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  def check(_, _), do: {:error, :invalid}
end
