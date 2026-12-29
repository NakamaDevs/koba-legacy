defmodule Koba.Delivery.Targets.Policy do
  @moduledoc "Validate a repository policy before looking at delivery evidence."

  @kinds ~w(server archive container homebrew hex mix alfred apk aab ios macos windows linux store package desktop_workflow)
  @key ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,79}\z/
  @repo ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,79}\/[A-Za-z0-9][A-Za-z0-9_.-]{0,79}\z/
  @sha ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/
  @digest ~r/\A[0-9a-f]{64}\z/

  def valid?(policy) do
    fields = ~w(repository number revision version checks destinations)

    keys?(policy, fields) and is_binary(policy["repository"]) and policy["repository"] =~ @repo and
      key?(policy["number"]) and is_binary(policy["revision"]) and policy["revision"] =~ @sha and
      key?(policy["version"]) and checks?(policy["checks"]) and
      destinations?(policy["destinations"])
  end

  defp checks?(checks) do
    is_list(checks) and length(checks) in 1..32 and unique?(checks) and
      Enum.all?(checks, &text?/1)
  end

  defp destinations?(destinations) do
    is_list(destinations) and length(destinations) in 1..32 and
      Enum.all?(destinations, &destination?/1) and Enum.any?(destinations, & &1["required"]) and
      unique?(Enum.map(destinations, & &1["id"]))
  end

  defp destination?(destination) do
    keys?(destination, ~w(id kind required signature reason)) and key?(destination["id"]) and
      destination["kind"] in @kinds and is_boolean(destination["signature"]) and
      case destination["required"] do
        true -> not Map.has_key?(destination, "reason")
        false -> text?(destination["reason"])
        _ -> false
      end
  end

  defp unique?(items), do: length(items) == length(Enum.uniq(items))

  def keys?(map, fields),
    do: is_map(map) and not is_struct(map) and Enum.all?(Map.keys(map), &(&1 in fields))

  def key?(value), do: is_binary(value) and value =~ @key
  def digest?(value), do: is_binary(value) and value =~ @digest

  def text?(value),
    do:
      is_binary(value) and byte_size(value) in 1..240 and String.valid?(value) and
        String.trim(value) != "" and not String.contains?(value, <<0>>)
end
