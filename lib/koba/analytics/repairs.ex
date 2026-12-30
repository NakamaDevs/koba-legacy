defmodule Koba.Analytics.Repairs do
  @moduledoc """
  Keep one local repair per workspace, repository, source and test stage.
  A recurring regression stops at the existing repair. No record can dispatch work.
  """

  import Ecto.Query, only: [from: 2]
  alias Koba.{Config, Repo, ServerMode, Workspace}
  alias Koba.Planner.{Item, Plan}
  alias Koba.Work.Attempt

  @links "analytics_repair_items"

  @table """
  CREATE TABLE IF NOT EXISTS repairs (
    workspace VARCHAR, repository VARCHAR, origin VARCHAR, step INTEGER,
    number VARCHAR, run VARCHAR, attempt VARCHAR, revision VARCHAR,
    first_at BIGINT, last_at BIGINT, baseline_seconds BIGINT, observed_seconds BIGINT,
    control_seconds BIGINT, resolved_at BIGINT, repeated_at BIGINT,
    PRIMARY KEY (workspace, repository, origin, step)
  );
  """

  @doc "The SQL that makes the table of the repairs."
  def table, do: @table

  @doc "`superseded` has the SQL values of the source attempts that a new comparison can replace."
  def sql(workspace, superseded \\ []) do
    @table <>
      """
      BEGIN TRANSACTION;
      CREATE TEMP TABLE comparison AS
      WITH measured AS (
        SELECT *, finished_at - started_at AS seconds,
          row_number() OVER (
            PARTITION BY repository, origin, step
            ORDER BY finished_at DESC, run DESC, attempt DESC
          ) AS rank
        FROM facts
        WHERE workspace = #{workspace} AND step IN (7,9,13,14)
          AND state = 'done' AND attempt_number = 1 AND origin IS NOT NULL
          AND finished_at > started_at AND finished_at <= observed_at
      )
      SELECT workspace, repository, origin, step,
        max(number) FILTER (rank = 1) AS number, max(run) FILTER (rank = 1) AS run,
        max(attempt) FILTER (rank = 1) AS attempt, max(revision) FILTER (rank = 1) AS revision,
        min(started_at) AS first_at, max(finished_at) AS last_at,
        min(started_at) FILTER (rank <= 5) AS recent_start,
        max(seconds) FILTER (rank <= 5) AS slowest,
        median(seconds) FILTER (rank > 5) AS baseline_seconds,
        median(seconds) FILTER (rank <= 5) AS observed_seconds
      FROM measured WHERE rank <= 10
      GROUP BY workspace, repository, origin, step HAVING count(*) = 10;

      #{replace(superseded)}
      -- A repair from before the facts had a revision gets the one of its attempt (#145).
      UPDATE repairs AS r SET revision = f.revision FROM facts AS f
      WHERE r.workspace = #{workspace} AND r.revision IS NULL AND f.revision IS NOT NULL
        AND f.workspace = r.workspace AND f.repository = r.repository AND f.run = r.run
        AND f.attempt = r.attempt;

      INSERT INTO repairs (workspace, repository, origin, step, number, run, attempt, revision,
        first_at, last_at, baseline_seconds, observed_seconds)
      SELECT workspace, repository, origin, step, number, run, attempt, revision,
        first_at, last_at, baseline_seconds, observed_seconds
      FROM comparison WHERE observed_seconds >= 2 * baseline_seconds
        AND observed_seconds >= baseline_seconds + 5
      ON CONFLICT DO NOTHING;

      UPDATE repairs AS r SET control_seconds = c.observed_seconds, resolved_at = c.last_at
      FROM comparison AS c
      WHERE r.workspace = c.workspace AND r.repository = c.repository
        AND r.origin = c.origin AND r.step = c.step AND r.resolved_at IS NULL
        AND c.recent_start > r.last_at AND c.slowest <= r.baseline_seconds * 1.25;

      UPDATE repairs AS r SET repeated_at = c.last_at
      FROM comparison AS c
      WHERE r.workspace = c.workspace AND r.repository = c.repository
        AND r.origin = c.origin AND r.step = c.step AND r.repeated_at IS NULL
        AND c.recent_start > r.resolved_at AND c.observed_seconds >= 2 * r.baseline_seconds
        AND c.observed_seconds >= r.baseline_seconds + 5;
      COMMIT;
      SELECT * FROM repairs WHERE workspace = #{workspace}
      ORDER BY resolved_at NULLS FIRST, repository, origin, step LIMIT 500;
      """
  end

  defp replace([]), do: ""

  defp replace(attempts) do
    """
    UPDATE repairs AS r SET number = c.number, run = c.run, attempt = c.attempt,
      revision = c.revision, first_at = c.first_at, last_at = c.last_at,
      baseline_seconds = c.baseline_seconds, observed_seconds = c.observed_seconds
    FROM comparison AS c
    WHERE r.workspace = c.workspace AND r.repository = c.repository
      AND r.origin = c.origin AND r.step = c.step AND r.resolved_at IS NULL
      AND r.attempt IN (#{Enum.join(attempts, ",")})
      AND c.observed_seconds >= 2 * c.baseline_seconds
      AND c.observed_seconds >= c.baseline_seconds + 5;
    """
  end

  @doc false
  def item(row) do
    key = {row["workspace"], row["repository"], row["origin"], row["step"]}
    baseline = row["baseline_seconds"]
    observed = row["observed_seconds"]
    step = row["step"]

    %{
      id: Koba.Workflow.Projection.digest(key),
      repository: row["repository"],
      origin: row["origin"],
      step: step,
      number: row["number"],
      run: row["run"],
      attempt: row["attempt"],
      revision: row["revision"],
      status: status(row),
      complaint: "The median for step #{step} increased from #{baseline} to #{observed} seconds.",
      baseline_seconds: baseline,
      observed_seconds: observed,
      control_seconds: row["control_seconds"],
      sample: 5,
      first_at: DateTime.from_unix!(row["first_at"]),
      last_at: DateTime.from_unix!(row["last_at"]),
      resolved_at: if(row["resolved_at"], do: DateTime.from_unix!(row["resolved_at"])),
      repeated_at: if(row["repeated_at"], do: DateTime.from_unix!(row["repeated_at"]))
    }
  end

  defp status(%{"repeated_at" => time}) when is_integer(time), do: "repeated"
  defp status(%{"resolved_at" => time}) when is_integer(time), do: "resolved"
  defp status(_), do: "open"

  @doc false
  def link([]), do: []

  def link(items) do
    config = if not ServerMode.on?() and is_nil(Workspace.config_error()), do: Workspace.config()
    existing = links(Enum.map(items, & &1.id))
    superseded = superseded(Enum.map(items, & &1.attempt))

    for repair <- items do
      entry = config && Config.find(config, repair.repository)

      cond do
        is_nil(entry) -> attach(repair, "outside_workspace")
        link = existing[repair.id] -> Map.merge(repair, link)
        repair.status == "open" and repair.attempt in superseded -> closed(repair)
        repair.status == "open" -> claim(repair, entry["repository"])
        true -> attach(repair, "closed")
      end
    end
  rescue
    _ -> Enum.map(items, &attach(&1, "unavailable"))
  end

  defp closed(repair), do: attach(%{repair | status: "superseded"}, "closed")

  # The operational record is newer than the copy in DuckDB.
  defp superseded(attempts) do
    Repo.all(from a in Attempt, where: a.id in ^attempts and a.old, select: a.id)
  end

  defp links(ids) do
    query =
      from l in @links,
        left_join: i in Item,
        on: i.id == l.item_id,
        where: l.repair_id in ^ids,
        select: {l.repair_id, %{item_id: i.id, plan_id: i.plan_id, item_state: i.state}}

    for {id, item} <- Repo.all(query), into: %{} do
      {id, if(item.item_id, do: item, else: attach(%{}, "removed"))}
    end
  end

  defp attach(repair, state) do
    Map.merge(repair, %{item_id: nil, plan_id: nil, item_state: state})
  end

  defp claim(repair, repository) do
    case Repo.transaction(fn ->
           {count, _} =
             Repo.insert_all(@links, [%{repair_id: repair.id}],
               on_conflict: :nothing,
               conflict_target: :repair_id
             )

           if count == 1, do: draft(repair, repository)
           {count, Map.fetch!(links([repair.id]), repair.id)}
         end) do
      {:ok, {count, link}} ->
        if count == 1, do: Phoenix.PubSub.broadcast(Koba.PubSub, "plans", :plans_changed)
        Map.merge(repair, link)

      {:error, _} ->
        attach(repair, "unavailable")
    end
  end

  defp source(repair) do
    number = if repair.number =~ "-", do: repair.number, else: "#" <> repair.number
    commit = if repair.revision, do: ", commit #{repair.revision}"
    "Source: #{number}, step #{repair.step}, attempt #{repair.attempt}#{commit}."
  end

  defp draft(repair, repository) do
    title = "Find the cause of the slow check in step #{repair.step}"

    plan =
      Repo.insert!(%Plan{
        repository: repository,
        prompt: title,
        state: "ready",
        message:
          "Koba found a repeated delay in #{repair.origin}. See the measurements in Work. " <>
            source(repair),
        created_at: DateTime.utc_now(:second)
      })

    item =
      Repo.insert!(%Item{
        plan_id: plan.id,
        position: 1,
        title: title,
        spec: """
        ## Goal

        Reduce the time of step #{repair.step} for #{repair.origin}.

        ## Criteria

        Given the same source and test stage
        When five new first attempts finish
        Then each time is within 25 percent of the baseline or faster.
        """,
        plan_text: """
        ## Plan

        1. Compare the slow attempts with the baseline in Work.
        2. Check the change that caused the delay.
        3. Test the correction and check the next five results.
        """
      })

    query = from l in @links, where: l.repair_id == ^repair.id
    {1, _} = Repo.update_all(query, set: [item_id: item.id])
  end
end
