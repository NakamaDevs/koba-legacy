defmodule Koba.Outbox.Policy do
  @moduledoc "The local test policy cannot grant a real action."

  @sha ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/
  @digest ~r/\A[0-9a-f]{64}\z/
  @id ~r/\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z/
  @repo ~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\/[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\z/
  @actions ~w(git tracker)

  def intent?(intent) do
    fields = ~w(workspace repository ticket revision action target digest)

    fields?(intent, fields) and id?(intent["workspace"]) and id?(intent["ticket"]) and
      id?(intent["target"]) and repo?(intent["repository"]) and intent["action"] in @actions and
      sha?(intent["revision"]) and is_binary(intent["digest"]) and intent["digest"] =~ @digest
  end

  def valid?(policy) do
    fields?(policy, ~w(workspace repositories)) and id?(policy["workspace"]) and
      is_map(policy["repositories"]) and map_size(policy["repositories"]) <= 32 and
      Enum.all?(policy["repositories"], fn {name, rules} ->
        repo?(name) and fields?(rules, ~w(revision actions protected)) and
          sha?(rules["revision"]) and list?(rules["actions"], &(&1 in @actions)) and
          list?(rules["protected"], &id?/1)
      end)
  end

  def permit(intent, policy) do
    rules = policy["repositories"][intent["repository"]]

    cond do
      intent["workspace"] != policy["workspace"] -> {:error, :workspace}
      is_nil(rules) or intent["action"] not in rules["actions"] -> {:error, :permission}
      intent["revision"] != rules["revision"] -> {:error, :stale_revision}
      intent["action"] == "git" and intent["target"] in rules["protected"] -> {:error, :protected}
      true -> :ok
    end
  end

  defp id?(value), do: is_binary(value) and value =~ @id
  defp repo?(value), do: is_binary(value) and value =~ @repo
  defp sha?(value), do: is_binary(value) and value =~ @sha

  defp fields?(map, keys),
    do: is_map(map) and not is_struct(map) and Enum.sort(Map.keys(map)) == Enum.sort(keys)

  defp list?(list, valid?), do: is_list(list) and length(list) <= 32 and Enum.all?(list, valid?)
end
