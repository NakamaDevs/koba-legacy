defmodule Koba.Analytics do
  @moduledoc "A bounded DuckDB store for delivery measurements. See K68."

  alias Koba.Analytics.Store

  @keys ~w(workspace repository number run attempt step try state queued_at started_at finished_at observed_at)a
  @text ~w(workspace repository number run attempt state)a
  @dates ~w(queued_at started_at finished_at observed_at)a
  @max_batch 500

  @doc "Save typed facts. A newer observation cannot reopen a finished attempt."
  def record(config, facts) do
    with :ok <- valid_facts(facts), do: Store.record(config, facts)
  end

  @doc false
  def collect(config, rows) do
    facts = Enum.map(rows, &Map.drop(&1, [:origin, :revision]))

    with :ok <- valid_facts(facts),
         true <- Enum.all?(rows, &measured?/1) || {:error, :invalid} do
      Store.record(config, rows)
    end
  end

  defp measured?(%{origin: origin, revision: revision}) do
    origin in [nil, "program/headless", "program/rex", "claude/headless", "claude/rex"] and
      (is_nil(revision) or
         (is_binary(revision) and revision =~ ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/))
  end

  defp measured?(_), do: false

  @doc "Read a summary for one workspace and optional repository and ticket."
  def summary(config, scope) do
    with :ok <- valid_scope(scope), do: Store.summary(config, scope)
  end

  @doc "Export a bounded list of typed facts."
  def export(config, scope) do
    with :ok <- valid_scope(scope), do: Store.export(config, scope)
  end

  @doc "Export a page. Pass `next` from the result as the next cursor."
  def export_page(config, scope, cursor \\ nil, limit \\ 500) do
    with :ok <- valid_scope(scope),
         true <- (is_integer(limit) and limit in 1..500) || {:error, :invalid},
         true <-
           (is_nil(cursor) or
              (is_list(cursor) and length(cursor) == 5 and Enum.all?(cursor, &valid_text?/1))) ||
             {:error, :invalid} do
      Store.export_page(config, scope, cursor, limit)
    end
  end

  @doc "Import typed facts. No SQL or file path is accepted as input."
  def import(config, facts), do: record(config, facts)

  @doc "Import facts only when every fact is in the requested scope."
  def import(config, scope, facts) do
    with :ok <- valid_scope(scope),
         :ok <- valid_facts(facts),
         true <-
           Enum.all?(facts, fn fact ->
             Enum.all?(scope, fn {key, value} -> fact[key] == value end)
           end) || {:error, :invalid} do
      Store.record(config, facts)
    end
  end

  defp valid_facts(facts) when is_list(facts) do
    cond do
      length(facts) > @max_batch -> {:error, :limit}
      Enum.all?(facts, &valid_fact?/1) -> :ok
      true -> {:error, :invalid}
    end
  end

  defp valid_facts(_), do: {:error, :invalid}

  defp valid_fact?(fact) when is_map(fact) do
    Enum.sort(Map.keys(fact)) == Enum.sort(@keys) and
      Enum.all?(@text, &valid_text?(fact[&1])) and
      is_integer(fact.step) and fact.step in 1..1_000_000 and
      is_integer(fact.try) and fact.try in 1..1_000_000 and
      Enum.all?(@dates, &(is_nil(fact[&1]) or valid_date?(fact[&1]))) and
      valid_date?(fact.observed_at)
  end

  defp valid_fact?(_), do: false

  defp valid_scope(scope) when is_map(scope) do
    keys = Map.keys(scope)

    if :workspace in keys and Enum.all?(keys, &(&1 in [:workspace, :repository, :number])) and
         Enum.all?(Map.values(scope), &valid_text?/1), do: :ok, else: {:error, :invalid}
  end

  defp valid_scope(_), do: {:error, :invalid}

  defp valid_date?(%DateTime{} = value) do
    match?({:ok, _}, DateTime.from_unix(DateTime.to_unix(value)))
  rescue
    _ -> false
  end

  defp valid_date?(_), do: false

  defp valid_text?(value),
    do: is_binary(value) and byte_size(value) in 1..256 and String.valid?(value)
end
