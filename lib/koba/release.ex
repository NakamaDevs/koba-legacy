defmodule Koba.Release do
  @moduledoc """
  The commands of a release, where Mix is not there. See `docs/specs/k37-run-on-a-server.md`.

      bin/koba eval Koba.Release.migrate
  """

  @app :koba
  @build Application.compile_env!(:koba, :build)

  @doc "The version for the pages. A built release of the owner has also its commit, from `scripts/local.pl`."
  def name do
    version = to_string(Application.spec(@app, :vsn))

    case @build do
      :local -> System.get_env("KOBA_RELEASE") || version
      :prod -> version
      _ -> version <> ", development copy"
    end
  end

  @doc """
  Shows as one line of JSON what a start of this version changes: the new migrations, the migrations that it does
  not know, and the work of the Koba that works now which a restart ends. It changes nothing. The other version can
  have other tables, so this uses plain SQL. See decisions 3 and 4 of `docs/specs/k51-fast-restart.md`.
  """
  def look, do: IO.puts("KOBA-LOOK " <> Jason.encode!(changes()))

  @doc "The same as a map."
  def changes do
    :ok = load()
    check_address(Application.fetch_env!(@app, Koba.Repo)[:url])

    {:ok, look, _started} =
      Ecto.Migrator.with_repo(Koba.Repo, fn repo ->
        there = migrated(repo)
        config = repo.config()

        %{
          new: versions() -- there,
          unknown: there -- versions(),
          work: if(there == [], do: [], else: work(repo)),
          flow: flow(repo),
          rex: rex(repo),
          database: config[:database],
          host: config[:hostname],
          port: config[:port] || 5432
        }
      end)

    look
  end

  defp migrated(repo) do
    if table?(repo, "schema_migrations"),
      do: repo |> rows("SELECT version FROM schema_migrations ORDER BY 1") |> List.flatten(),
      else: []
  end

  defp table?(repo, name),
    do: rows(repo, "SELECT to_regclass('public.#{name}') IS NOT NULL") == [[true]]

  defp rows(repo, sql), do: repo.query!(sql, [], log: false).rows

  # The column `engine` can be missing, and JSON permits that.
  @engine "coalesce(to_jsonb(r)->>'engine', 'runner')"
  @headless "FROM work_runs r WHERE r.finished_at IS NULL AND r.place = 'headless' AND #{@engine}"

  defp flow(repo) do
    if table?(repo, "work_runs"),
      do: repo |> rows("SELECT count(*) #{@headless} = 'flow'") |> hd() |> hd(),
      else: 0
  end

  # An open run can wait for a decision. This counts runs, not live processes.
  defp rex(repo) do
    if table?(repo, "work_runs") do
      [[count]] =
        rows(repo, "SELECT count(*) FROM work_runs WHERE finished_at IS NULL AND place = 'rex'")

      count
    else
      0
    end
  end

  # The same work that Koba.Work.Server, Koba.Tasks, and Koba.Planner end or start again at their start.
  defp work(repo) do
    [
      {"work_runs",
       "SELECT r.repository || '#' || r.number, a.step #{@headless} <> 'flow' AND r.mode = 'steps'",
       "JOIN work_attempts a ON a.run_id = r.id AND a.kind <> 'owner' AND a.state IN ('starting', 'working', 'waits')",
       fn [ticket, step] -> "#{ticket}: step #{step} ends, and starts again after the restart" end},
      {"work_runs",
       "SELECT r.repository || '#' || r.number #{@headless} <> 'flow' AND r.mode = 'single'", nil,
       fn [ticket] -> "#{ticket}: the agent ends. Send it a message to go on" end},
      {"task_runs", "SELECT task_id FROM task_runs WHERE state = 'running'", nil,
       fn [task] -> "The review #{task} ends, and so does its queue. Start it again" end},
      {"plans", "SELECT repository FROM plans WHERE state = 'works'", nil,
       fn [name] -> "The plan for #{name} ends. Try again" end},
      {"plan_items", "SELECT title FROM plan_items WHERE state = 'writes'", nil,
       fn [title] ->
         "The draft \"#{title}\" goes to the tracker now. Look there before you try again"
       end}
    ]
    |> Enum.filter(fn {table, _, _, _} -> table?(repo, table) end)
    |> Enum.flat_map(fn {_, sql, join, text} ->
      sql = if join, do: String.replace(sql, "work_runs r", "work_runs r #{join}"), else: sql
      repo |> rows(sql <> " ORDER BY 1") |> Enum.map(text)
    end)
  end

  @doc """
  Runs the new migrations, and starts no part of Koba. It refuses a database that a newer version changed,
  because this version cannot know what is different there.
  """
  def migrate do
    :ok = load()

    for repo <- Application.fetch_env!(@app, :ecto_repos) do
      check_address(Application.fetch_env!(@app, repo)[:url])

      {:ok, _versions, _started} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          refuse_newer(Ecto.Migrator.migrated_versions(repo) -- versions())
          Ecto.Migrator.run(repo, folder(), :up, all: true)
        end)
    end

    :ok
  end

  defp load do
    case Application.load(@app) do
      {:error, {:already_loaded, @app}} -> :ok
      result -> result
    end
  end

  # The error of Ecto shows the complete address with its password. With a special character in the password, a
  # part of it can also look like the host.
  defp check_address(url) do
    if url && !(url =~ ~r{\A[a-z]+://([^/?#@]+@)?[^/?#@]+/[^/?#@]+(\?[^#@]*)?\z}) do
      raise "DATABASE_URL is not correct. A password in it can have only letters and digits, or each other " <>
              "character must be encoded. Nothing changed."
    end
  end

  defp refuse_newer([]), do: :ok

  defp refuse_newer(unknown) do
    raise "The database is newer than this version of Koba, so nothing changed. It has these unknown " <>
            "migrations: #{Enum.join(Enum.sort(unknown), ", ")}. Restore the backup of this version " <>
            "first, or use the newer version. See docs/server.md."
  end

  defp versions do
    for file <- Path.wildcard(Path.join(folder(), "*.exs")),
        {version, "_" <> _} <- [Integer.parse(Path.basename(file))],
        do: version
  end

  defp folder, do: Application.app_dir(@app, "priv/repo/migrations")
end
