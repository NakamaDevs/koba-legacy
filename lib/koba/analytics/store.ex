defmodule Koba.Analytics.Store do
  @moduledoc false
  alias Koba.Analytics.Process

  @fields ~w(workspace repository number run attempt step try state queued_at started_at finished_at observed_at)a
  @date_fields ~w(queued_at started_at finished_at observed_at)a
  @setup "SET threads=1; SET memory_limit='64MB'; SET max_temp_directory_size='0B'; SET enable_external_access=false; SET autoinstall_known_extensions=false; SET autoload_known_extensions=false; "
  @table "CREATE TABLE IF NOT EXISTS facts (workspace VARCHAR NOT NULL, repository VARCHAR NOT NULL, number VARCHAR NOT NULL, run VARCHAR NOT NULL, attempt VARCHAR NOT NULL, step INTEGER NOT NULL, attempt_number INTEGER NOT NULL, state VARCHAR NOT NULL, queued_at BIGINT, started_at BIGINT, finished_at BIGINT, observed_at BIGINT NOT NULL, PRIMARY KEY (workspace, repository, number, run, attempt)); "
  @metadata "ALTER TABLE facts ADD COLUMN IF NOT EXISTS origin VARCHAR; ALTER TABLE facts ADD COLUMN IF NOT EXISTS revision VARCHAR; " <>
              "ALTER TABLE facts ADD COLUMN IF NOT EXISTS cost_micros BIGINT; ALTER TABLE facts ADD COLUMN IF NOT EXISTS tokens BIGINT; " <>
              "ALTER TABLE facts ADD COLUMN IF NOT EXISTS peak_memory_mib BIGINT; ALTER TABLE facts ADD COLUMN IF NOT EXISTS peak_disk_mib BIGINT; " <>
              "ALTER TABLE facts ADD COLUMN IF NOT EXISTS test_seconds BIGINT; ALTER TABLE facts ADD COLUMN IF NOT EXISTS host_class VARCHAR; "
  # What a measurement has more than the times. An export and an import keep these (K68, #148, #145).
  @more ~w(origin revision cost_micros tokens peak_memory_mib peak_disk_mib test_seconds host_class)a
  @more_cols Enum.join(@more, ",")
  @cols "workspace,repository,number,run,attempt,step,attempt_number,state,queued_at,started_at,finished_at,observed_at"
  @select "workspace,repository,number,run,attempt,step,attempt_number AS try,state,queued_at,started_at,finished_at,observed_at," <>
            @more_cols

  @doc """
  `mode` says who has the facts. `:measured` is the collector of this Koba: its origin and revision win.
  `:imported` is an export of another place: it fills an empty origin, and it never replaces one.
  `:plain` has no origin.
  """
  def record(config, facts, mode \\ nil) do
    mode =
      mode || if(facts != [] and Map.has_key?(hd(facts), :origin), do: :measured, else: :plain)

    inserts =
      if Enum.uniq_by(facts, &{&1.workspace, &1.repository, &1.number, &1.run, &1.attempt}) ==
           facts do
        insert(facts, mode)
      else
        Enum.map_join(facts, " ", &insert([&1], mode))
      end

    sql = @table <> @metadata <> "BEGIN TRANSACTION; " <> inserts <> " COMMIT; SELECT 1 AS ok;"
    with {:ok, _} <- execute(config, sql, false), do: :ok
  end

  def repairs(config, workspace, superseded \\ []) do
    sql = Koba.Analytics.Repairs.sql(value(workspace), Enum.map(superseded, &value/1))

    with {:ok, rows} <- execute(config, sql, false) do
      {:ok, Enum.map(rows, &Koba.Analytics.Repairs.item/1)}
    end
  rescue
    _ -> {:error, :database}
  end

  def summary(config, scope) do
    sql = """
    SELECT grouping(step) AS total, step, count(*) AS sample,
      count(*) FILTER (WHERE state IN ('failed','returned','base','changes_needed')) AS failures,
      count(*) FILTER (WHERE state NOT IN ('starting','working','waits')) AS ended,
      count(*) FILTER (WHERE attempt_number > 1) AS retries,
      count(*) FILTER (WHERE finished_at IS NULL) AS open,
      min(started_at) AS first_at, max(coalesce(finished_at, started_at)) AS last_at,
      max(observed_at) AS observed_at,
      count(duration) AS duration_sample, quantile_cont(duration, 0.5) AS duration_p50,
      quantile_cont(duration, 0.9) AS duration_p90, quantile_cont(duration, 0.95) AS duration_p95,
      count(queue) AS queue_sample, quantile_cont(queue, 0.5) AS queue_p50,
      quantile_cont(queue, 0.9) AS queue_p90, quantile_cont(queue, 0.95) AS queue_p95,
      count(cost_micros) AS cost_sample, sum(cost_micros)::BIGINT AS cost_micros,
      count(tokens) AS tokens_sample, sum(tokens)::BIGINT AS tokens,
      min(seen_at) FILTER (WHERE duration IS NOT NULL) AS duration_first, max(seen_at) FILTER (WHERE duration IS NOT NULL) AS duration_last,
      min(seen_at) FILTER (WHERE queue IS NOT NULL) AS queue_first, max(seen_at) FILTER (WHERE queue IS NOT NULL) AS queue_last,
      min(seen_at) FILTER (WHERE cost_micros IS NOT NULL) AS cost_first, max(seen_at) FILTER (WHERE cost_micros IS NOT NULL) AS cost_last,
      min(seen_at) FILTER (WHERE tokens IS NOT NULL) AS tokens_first, max(seen_at) FILTER (WHERE tokens IS NOT NULL) AS tokens_last
    FROM (SELECT *, coalesce(finished_at, started_at) AS seen_at, CASE WHEN finished_at >= started_at THEN (finished_at-started_at)::DOUBLE END AS duration,
      CASE WHEN started_at >= queued_at THEN (started_at-queued_at)::DOUBLE END AS queue
      FROM facts WHERE #{filter(scope)})
    GROUP BY GROUPING SETS ((), (step)) ORDER BY total DESC, step;
    """

    with {:ok, rows} <- execute(config, sql, true) do
      case rows do
        [total | steps] ->
          {:ok,
           Map.put(
             aggregate(total),
             :steps,
             Enum.map(steps, &Map.put(aggregate(&1), :step, &1["step"]))
           )}

        _ ->
          {:error, :database}
      end
    end
  rescue
    _ -> {:error, :database}
  end

  def export(config, scope) do
    sql =
      "SELECT #{@select} FROM facts WHERE #{filter(scope)} ORDER BY workspace,repository,number,run,attempt LIMIT 501;"

    with {:ok, rows} <- execute(config, sql, true),
         true <- length(rows) <= 500 || {:error, :limit} do
      {:ok, Enum.map(rows, &fact/1)}
    end
  rescue
    _ -> {:error, :database}
  end

  def export_page(config, scope, cursor, limit) do
    after_clause =
      if cursor,
        do:
          " AND (workspace,repository,number,run,attempt) > (" <>
            Enum.map_join(cursor, ",", &value/1) <> ")",
        else: ""

    sql =
      "SELECT #{@select} FROM facts WHERE #{filter(scope)}#{after_clause} ORDER BY workspace,repository,number,run,attempt LIMIT #{limit + 1};"

    with {:ok, rows} <- execute(config, sql, true) do
      facts = rows |> Enum.take(limit) |> Enum.map(&fact/1)
      last = List.last(facts)

      next =
        if length(rows) > limit,
          do: Enum.map([:workspace, :repository, :number, :run, :attempt], &last[&1])

      {:ok, %{facts: facts, next: next}}
    end
  rescue
    _ -> {:error, :database}
  end

  defp aggregate(row) do
    sample = row["sample"]

    %{
      sample: sample,
      failures: row["failures"],
      # The part of the ended attempts that failed. An open attempt has no result, so it is not in the rate.
      ended: row["ended"],
      failure_rate: if(row["ended"] in [nil, 0], do: nil, else: row["failures"] / row["ended"]),
      retries: row["retries"],
      open: row["open"],
      open_fraction: if(sample == 0, do: 0.0, else: row["open"] / sample),
      first_at: date(row["first_at"]),
      last_at: date(row["last_at"]),
      observed_at: date(row["observed_at"]),
      duration: metric(row, "duration"),
      queue: metric(row, "queue"),
      # A sample of 0 says that the value is unknown, and not that it is 0.
      cost:
        Map.merge(
          %{sample: row["cost_sample"] || 0, micros: row["cost_micros"]},
          range(row, "cost")
        ),
      tokens:
        Map.merge(
          %{sample: row["tokens_sample"] || 0, total: row["tokens"]},
          range(row, "tokens")
        )
    }
  end

  defp metric(row, key),
    do:
      Map.merge(
        %{
          sample: row[key <> "_sample"],
          p50: row[key <> "_p50"],
          p90: row[key <> "_p90"],
          p95: row[key <> "_p95"]
        },
        range(row, key)
      )

  # The observation window of one metric: the first and the last attempt that gave it a sample.
  defp range(row, key),
    do: %{first_at: date(row[key <> "_first"]), last_at: date(row[key <> "_last"])}

  @health "CREATE TABLE IF NOT EXISTS health (workspace VARCHAR NOT NULL, repository VARCHAR NOT NULL, page VARCHAR NOT NULL, observed_at BIGINT NOT NULL, ok BOOLEAN NOT NULL, status INTEGER, millis BIGINT, PRIMARY KEY (workspace, repository, page, observed_at)); "
  @health_days 30

  @doc """
  Save the reads of health pages (#145). They are in their own table, apart from the delivery facts.
  A row has no address: `page` is a short hash of it. Reads older than #{@health_days} days go.
  """
  def health_record(config, workspace, rows, %DateTime{} = now) do
    old = DateTime.to_unix(now) - @health_days * 86_400

    inserts =
      Enum.map_join(rows, " ", fn row ->
        values =
          [workspace, row.repository, row.page, now, row.ok, row.status, row.millis]
          |> Enum.map_join(",", &value/1)

        "INSERT INTO health VALUES (#{values}) ON CONFLICT DO NOTHING;"
      end)

    sql =
      @health <>
        "BEGIN TRANSACTION; DELETE FROM health WHERE observed_at < #{old}; " <>
        inserts <> " COMMIT; SELECT 1 AS ok;"

    with {:ok, _} <- execute(config, sql, false), do: :ok
  rescue
    _ -> {:error, :database}
  end

  @doc "For each health page of one workspace: the count of reads, the good reads, the window and the last result."
  def health_summary(config, workspace) do
    sql =
      @health <>
        "SELECT repository, page, count(*) AS sample, count(*) FILTER (WHERE ok) AS good, " <>
        "min(observed_at) AS first_at, max(observed_at) AS last_at, arg_max(ok, observed_at) AS last_ok " <>
        "FROM health WHERE workspace=#{value(workspace)} GROUP BY repository, page ORDER BY repository, page;"

    with {:ok, rows} <- execute(config, sql, false) do
      {:ok,
       for row <- rows do
         %{
           repository: row["repository"],
           page: row["page"],
           sample: row["sample"],
           good: row["good"],
           first_at: date(row["first_at"]),
           last_at: date(row["last_at"]),
           last_ok: row["last_ok"] == true
         }
       end}
    end
  rescue
    _ -> {:error, :database}
  end

  defp fact(row),
    do:
      Map.new(@fields ++ @more, fn key ->
        {key, if(key in @date_fields, do: date(row[to_string(key)]), else: row[to_string(key)])}
      end)

  @doc "The workspaces that a file has, at most 100. An experiment file can have a name that Koba does not know."
  def workspaces(config) do
    sql = "SELECT DISTINCT workspace FROM facts ORDER BY workspace LIMIT 100;"

    with {:ok, rows} <- execute(config, sql, true) do
      {:ok, for(%{"workspace" => name} <- rows, is_binary(name), do: name)}
    end
  rescue
    _ -> {:error, :database}
  end

  @doc """
  Give the rows of the name `old` the workspace ID `new` (#122). The file of a Koba from before the change
  has the old name in each row. A row that the new ID already has is not made again.
  """
  def rename(config, old, new) do
    old = value(old)
    new = value(new)

    moves =
      Enum.map_join(
        [
          {"facts", ~w(repository number run attempt)},
          {"repairs", ~w(repository origin step)},
          {"health", ~w(repository page observed_at)}
        ],
        " ",
        fn {table, keys} ->
          same = Enum.map_join(keys, " AND ", &"n.#{&1}=o.#{&1}")

          "DELETE FROM #{table} AS o WHERE o.workspace=#{old} AND EXISTS " <>
            "(SELECT 1 FROM #{table} AS n WHERE n.workspace=#{new} AND #{same}); " <>
            "UPDATE #{table} SET workspace=#{new} WHERE workspace=#{old};"
        end
      )

    sql =
      @table <>
        @metadata <>
        @health <>
        Koba.Analytics.Repairs.table() <>
        "BEGIN TRANSACTION; " <> moves <> " COMMIT; SELECT 1 AS ok;"

    with {:ok, _} <- execute(config, sql, false), do: :ok
  rescue
    _ -> {:error, :database}
  end

  @doc """
  The facts of `default` that are of the same attempts as `facts` get the workspace ID of their run (#122).
  So a replay makes no second row for an attempt of a different workspace.
  """
  def move(_config, _default, []), do: :ok

  def move(config, default, facts) do
    values =
      Enum.map_join(facts, ",", fn fact ->
        "(" <> Enum.map_join([fact.workspace, fact.run, fact.attempt], ",", &value/1) <> ")"
      end)

    sql =
      "BEGIN TRANSACTION; UPDATE facts AS f SET workspace=v.workspace FROM (VALUES #{values}) AS v(workspace, run, attempt) " <>
        "WHERE f.workspace=#{value(default)} AND f.run=v.run AND f.attempt=v.attempt AND NOT EXISTS " <>
        "(SELECT 1 FROM facts AS n WHERE n.workspace=v.workspace AND n.repository=f.repository AND n.number=f.number " <>
        "AND n.run=f.run AND n.attempt=f.attempt); COMMIT; SELECT 1 AS ok;"

    with {:ok, _} <- execute(config, @table <> @metadata <> sql, false), do: :ok
  rescue
    _ -> {:error, :database}
  end

  @doc "Adds the newer columns to an older file, so a read of it does not fail."
  def prepare(config) do
    with {:ok, _} <- execute(config, @table <> @metadata <> "SELECT 1 AS ok;", false), do: :ok
  end

  defp date(nil), do: nil
  defp date(seconds), do: DateTime.from_unix!(seconds)

  defp insert([], _mode), do: ""

  defp insert(facts, mode) do
    fields = @fields ++ @more

    values =
      Enum.map_join(facts, "),(", fn fact -> Enum.map_join(fields, ",", &value(fact[&1])) end)

    # Collectors can supersede a result within one clock tick. Imported facts have no
    # authority over the collector's classification of a local execution.
    metadata =
      case mode do
        :measured ->
          "origin=excluded.origin, revision=excluded.revision, "

        :imported ->
          "origin=coalesce(facts.origin, excluded.origin), revision=coalesce(facts.revision, excluded.revision), "

        :plain ->
          ""
      end

    change =
      if mode == :measured,
        do:
          " OR facts.origin IS DISTINCT FROM excluded.origin" <>
            " OR (facts.cost_micros IS DISTINCT FROM excluded.cost_micros AND excluded.cost_micros IS NOT NULL)",
        else: ""

    "INSERT INTO facts (#{@cols},#{@more_cols}) VALUES (#{values}) ON CONFLICT (workspace,repository,number,run,attempt) DO UPDATE SET " <>
      metadata <>
      "cost_micros=coalesce(excluded.cost_micros, facts.cost_micros), tokens=coalesce(excluded.tokens, facts.tokens), " <>
      "peak_memory_mib=coalesce(excluded.peak_memory_mib, facts.peak_memory_mib), peak_disk_mib=coalesce(excluded.peak_disk_mib, facts.peak_disk_mib), " <>
      "test_seconds=coalesce(excluded.test_seconds, facts.test_seconds), host_class=coalesce(excluded.host_class, facts.host_class), " <>
      "step=excluded.step, attempt_number=excluded.attempt_number, state=excluded.state, queued_at=coalesce(excluded.queued_at, facts.queued_at), " <>
      "started_at=excluded.started_at, finished_at=excluded.finished_at, observed_at=excluded.observed_at " <>
      "WHERE (excluded.observed_at > facts.observed_at OR (excluded.observed_at = facts.observed_at AND ((facts.finished_at IS NULL AND excluded.finished_at IS NOT NULL) OR (facts.queued_at IS NULL AND excluded.queued_at IS NOT NULL)#{change}))) " <>
      "AND (facts.finished_at IS NULL OR excluded.finished_at IS NOT NULL);"
  end

  defp value(nil), do: "NULL"
  defp value(true), do: "TRUE"
  defp value(false), do: "FALSE"
  defp value(%DateTime{} = date), do: Integer.to_string(DateTime.to_unix(date))
  defp value(number) when is_integer(number), do: Integer.to_string(number)

  defp value(text) when is_binary(text),
    do: "decode(unhex('" <> Base.encode16(text, case: :lower) <> "'))"

  defp filter(scope),
    do: Enum.map_join(scope, " AND ", fn {key, val} -> "#{key}=#{value(val)}" end)

  defp execute(config, sql, read?) do
    with :ok <- config(config),
         :ok <- available(config),
         :ok <- exists(config, read?) do
      run(config, @setup <> sql, read?)
    end
  end

  defp config(%{path: path, executable: executable, timeout: timeout})
       when is_binary(path) and is_binary(executable) and is_integer(timeout) and
              timeout in 100..30_000 do
    if Path.type(path) == :absolute and Path.type(executable) == :absolute and
         not String.contains?(path, <<0>>), do: :ok, else: {:error, :invalid}
  end

  defp config(_), do: {:error, :invalid}

  defp available(config),
    do: if(File.regular?(config.executable), do: :ok, else: {:error, :unavailable})

  defp exists(config, true),
    do: if(File.regular?(config.path), do: :ok, else: {:error, :not_found})

  defp exists(_, false), do: :ok

  defp run(config, sql, read?) do
    root =
      Path.join(
        System.tmp_dir!(),
        "koba-duckdb-" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
      )

    with :ok <- File.mkdir(root), :ok <- File.chmod(root, 0o700) do
      try do
        file = Path.join(root, "query.sql")
        :ok = File.write(file, sql, [:exclusive])
        :ok = File.chmod(file, 0o600)

        mode = if read?, do: ["-readonly"], else: []

        args =
          ["-no-agent", "-init", "/dev/null", "-bail", "-json"] ++
            mode ++ [config.path, "-f", file]

        case Process.run(config.executable, args, root, config.timeout, config.path) do
          {:ok, {output, status}} -> result(output, status)
          error -> error
        end
      after
        File.rm_rf(root)
      end
    else
      _ -> {:error, :unavailable}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  defp result(output, status) do
    case {output, status} do
      {output, 0} ->
        case Jason.decode(output) do
          {:ok, rows} when is_list(rows) -> {:ok, rows}
          _ -> {:error, :database}
        end

      {_, 124} ->
        {:error, :timeout}

      {_, 127} ->
        {:error, :unavailable}

      {output, _} ->
        # A checksum error also has the word "block".
        if String.contains?(output, ["Could not set lock on file", "Conflicting lock is held"]),
          do: {:error, :busy},
          else: {:error, :database}
    end
  end
end
