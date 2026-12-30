defmodule Koba.Analytics do
  @moduledoc "A bounded DuckDB store for delivery measurements. See K68."

  alias Koba.Analytics.Store

  @keys ~w(workspace repository number run attempt step try state queued_at started_at finished_at observed_at)a
  @text ~w(workspace repository number run attempt state)a
  @dates ~w(queued_at started_at finished_at observed_at)a
  # A fact can have these. An export has them, and an import keeps them (#148). The cost is in millionths
  # of a dollar, and `tokens` is a count. Nil says that the value is unknown.
  # The peaks are in MiB: the memory and the disk space that the computer lost from the start of the attempt
  # to its end. `test_seconds` is the time of the programs that ran checks. `host_class` is the kind of
  # computer, for example "local/darwin" or "rex", and never its name (#145).
  @optional ~w(origin revision cost_micros tokens peak_memory_mib peak_disk_mib test_seconds host_class)a
  @origins [nil, "program/headless", "program/rex", "claude/headless", "claude/rex"]
  @max_batch 500

  @doc """
  The program `duckdb` that the closed process of the store can run (#148).

  `KOBA_DUCKDB` wins. A shim of mise in the `PATH` is not the program: it reads the settings of mise from
  the environment and the home folder, and the store gives it neither of them. So mise gives the real file.
  """
  def executable(env \\ System.get_env()) do
    env["KOBA_DUCKDB"] || real(find(env["PATH"]), env)
  end

  defp find(nil), do: System.find_executable("duckdb")

  defp find(path) do
    case :os.find_executable(~c"duckdb", String.to_charlist(path)) do
      false -> nil
      found -> List.to_string(found)
    end
  end

  defp real(nil, _env), do: nil

  defp real(found, env) do
    with false <- Koba.ServerMode.on?(),
         {:ok, target} <- File.read_link(found),
         mise = Path.expand(target, Path.dirname(found)),
         "mise" <- Path.basename(mise),
         root = env["MISE_PROJECT_ROOT"],
         options = if(is_binary(root) and File.dir?(root), do: [cd: root], else: []),
         {output, 0} <-
           Koba.Program.cmd(mise, ["which", "duckdb"], [stderr_to_stdout: true] ++ options),
         file = String.trim(output),
         true <- Path.type(file) == :absolute and File.regular?(file) do
      file
    else
      _ -> found
    end
  rescue
    _ -> found
  end

  @doc "Save typed facts. A newer observation cannot reopen a finished attempt."
  def record(config, facts) do
    with :ok <- valid_facts(facts), do: Store.record(config, facts)
  end

  @doc false
  def collect(config, rows) do
    with :ok <- valid_facts(rows),
         true <- Enum.all?(rows, &match?(%{origin: _, revision: _}, &1)) || {:error, :invalid} do
      Store.record(config, Enum.map(rows, &complete/1), :measured)
    end
  end

  defp measured?(fact) do
    origin = fact[:origin]
    revision = fact[:revision]

    origin in @origins and
      (is_nil(revision) or
         (is_binary(revision) and revision =~ ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/)) and
      count?(fact[:cost_micros]) and count?(fact[:tokens]) and
      count?(fact[:peak_memory_mib]) and count?(fact[:peak_disk_mib]) and
      count?(fact[:test_seconds]) and host?(fact[:host_class])
  end

  defp host?(nil), do: true
  defp host?(class), do: is_binary(class) and class =~ ~r/\A[a-z0-9][a-z0-9_\/-]{0,63}\z/

  defp count?(nil), do: true
  defp count?(number), do: is_integer(number) and number in 0..1_000_000_000_000

  # Each fact of one batch has the same keys, so one statement can have all of them.
  defp complete(fact), do: Map.merge(Map.new(@optional, &{&1, nil}), fact)

  @doc "The keys that a fact must have, and the ones that it can have."
  def keys, do: {@keys, @optional}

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
  def import(config, facts) do
    with :ok <- valid_facts(facts),
         do: Store.record(config, Enum.map(facts, &complete/1), :imported)
  end

  @doc "Import facts only when every fact is in the requested scope."
  def import(config, scope, facts) do
    with :ok <- valid_scope(scope),
         :ok <- valid_facts(facts),
         true <-
           Enum.all?(facts, fn fact ->
             Enum.all?(scope, fn {key, value} -> fact[key] == value end)
           end) || {:error, :invalid} do
      Store.record(config, Enum.map(facts, &complete/1), :imported)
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
    Enum.sort(Map.keys(fact) -- @optional) == Enum.sort(@keys) and
      measured?(fact) and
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
