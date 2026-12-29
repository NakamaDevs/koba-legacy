defmodule Koba.ReleaseTest do
  @moduledoc """
  `Koba.Release.migrate` of `docs/specs/k37-run-on-a-server.md`. It runs in an own Erlang, as in the image,
  because Koba already works in the one of the tests. The database is new, and the test removes it.
  """
  use ExUnit.Case, async: true

  # A new Erlang has 15 seconds for its start by default, and a call has 5. That is too short on a computer
  # with much other work. Each test starts at most two, so it also gets more than the normal 60 seconds.
  @moduletag timeout: 600_000
  @limit 120_000

  @unknown 99_991_231_235_959

  setup do
    config = Application.fetch_env!(:koba, Koba.Repo)
    name = "koba_test_release_#{System.pid()}_#{System.unique_integer([:positive])}"
    server = Keyword.take(config, ~w(username password hostname port)a)

    {:ok, admin} = Postgrex.start_link(server ++ [database: "postgres"])
    Postgrex.query!(admin, ~s(CREATE DATABASE "#{name}"), [])

    on_exit(fn ->
      {:ok, admin} = Postgrex.start_link(server ++ [database: "postgres"])
      Postgrex.query!(admin, ~s(DROP DATABASE "#{name}" WITH \(FORCE\)), [])
    end)

    database = start_supervised!({Postgrex, server ++ [database: name]})
    %{database: database, repo: server ++ [database: name]}
  end

  # The calls run in a new Erlang that only knows the settings of this database.
  defp migrate(repo), do: release(repo, :migrate)

  defp release(repo, function) do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])

    {:ok, peer, _node} =
      :peer.start(%{connection: :standard_io, args: paths, wait_boot: @limit})

    call = &:peer.call(peer, &1, &2, &3, @limit)

    try do
      {:ok, _} = call.(Application, :ensure_all_started, [:logger])
      :ok = call.(Logger, :configure, [[level: :error]])
      :ok = call.(Application, :load, [:koba])
      :ok = call.(Application, :put_env, [:koba, :ecto_repos, [Koba.Repo]])
      :ok = call.(Application, :put_env, [:koba, Koba.Repo, repo])

      result =
        try do
          call.(Koba.Release, function, [])
        catch
          _kind, reason -> {:error, inspect(reason)}
        end

      started =
        for {name, _, _} <- call.(:application, :which_applications, []), do: name

      names = call.(:erlang, :registered, [])
      {result, started, names}
    after
      :peer.stop(peer)
    end
  end

  defp columns(database) do
    Postgrex.query!(
      database,
      "SELECT table_name, column_name, data_type FROM information_schema.columns " <>
        "WHERE table_schema = 'public' ORDER BY 1, 2",
      []
    ).rows
  end

  defp migrations(database),
    do:
      Postgrex.query!(
        database,
        "SELECT version, inserted_at FROM schema_migrations ORDER BY 1",
        []
      ).rows

  test "K37-AC9 makes all tables, changes nothing the second time, and starts no part of Koba", %{
    database: database,
    repo: repo
  } do
    assert {:ok, started, names} = migrate(repo)

    files = Path.wildcard(Application.app_dir(:koba, "priv/repo/migrations/*.exs"))
    before = {columns(database), migrations(database)}
    assert length(elem(before, 1)) == length(files)
    assert Enum.any?(elem(before, 0), &match?(["computers" | _], &1))

    refute :koba in started
    refute :phoenix in started

    for name <- names,
        do: refute(String.starts_with?(inspect(name), ["Koba", "KobaWeb"]), inspect(name))

    assert {:ok, _, _} = migrate(repo)
    assert {columns(database), migrations(database)} == before
  end

  test "K37-AC10 refuses a database that is newer than the image, and changes nothing", %{
    database: database,
    repo: repo
  } do
    Postgrex.query!(
      database,
      "CREATE TABLE schema_migrations (version bigint PRIMARY KEY, inserted_at timestamp(0))",
      []
    )

    Postgrex.query!(database, "INSERT INTO schema_migrations VALUES ($1, now())", [@unknown])
    before = {columns(database), migrations(database)}

    assert {{:error, text}, _, _} = migrate(repo)
    assert text =~ "#{@unknown}"
    assert text =~ "Restore the backup of this version"
    refute text =~ repo[:password] <> "@"
    assert {columns(database), migrations(database)} == before
  end

  test "K37-AC9 an error of a wrong address does not show the password" do
    for password <- ["invented#text", "invented/text", "invented?text", "invented@text"] do
      url = "ecto://koba:#{password}@koba-db.example.test/koba"
      assert {{:error, text}, _, _} = migrate(url: url)
      assert text =~ "DATABASE_URL is not correct"
      refute text =~ "invented"
    end
  end

  test "K51-AC5 look shows the new migrations and the work that a restart ends, and changes nothing",
       %{
         database: database,
         repo: repo
       } do
    # Another version of Koba can have other tables, so `look` must not need the ones of this version.
    look = fn ->
      {look, _, _} = release(repo, :changes)
      look
    end

    assert %{unknown: [], work: [], new: new} = look.()

    assert length(new) ==
             length(Path.wildcard(Application.app_dir(:koba, "priv/repo/migrations/*.exs")))

    assert columns(database) == []

    {:ok, _, _} = migrate(repo)

    run =
      "INSERT INTO work_runs (id, repository, number, title, place, mode, clone, folder, branch, "

    run =
      run <>
        "prompt, state, started_at, changed_at, finished_at) VALUES (gen_random_uuid(), 'example/repo', "

    for {number, place, mode, finished} <- [
          {"1", "headless", "steps", "NULL"},
          {"2", "headless", "single", "NULL"},
          {"3", "rex", "steps", "NULL"},
          {"4", "headless", "steps", "now()"}
        ] do
      Postgrex.query!(
        database,
        run <>
          "'#{number}', 'T', '#{place}', '#{mode}', '/c', '/f', 'b', '', 'working', now(), now(), #{finished})",
        []
      )
    end

    Postgrex.query!(
      database,
      "INSERT INTO work_attempts (id, run_id, position, step, attempt, kind, state, started_at) " <>
        "SELECT gen_random_uuid(), id, 1, 9, 1, 'program', 'working', now() FROM work_runs",
      []
    )

    Postgrex.query!(
      database,
      "INSERT INTO plans (repository, prompt, state, created_at) VALUES ('example/repo', 'p', 'works', now())",
      []
    )

    Postgrex.query!(
      database,
      "INSERT INTO task_runs (task_id, trigger, state, steps, started_at) " <>
        "VALUES ('review', 'manual', 'running', '{}', now())",
      []
    )

    assert %{new: [], unknown: [], flow: 0, rex: 1, work: work} = look.()

    assert [
             "example/repo#1: step 9 ends" <> _,
             "example/repo#2: the agent ends" <> _,
             "The review review ends" <> _,
             "The plan for example/repo ends" <> _
           ] = work

    # A run whose headless steps go on without Koba (#100). The column can already be there.
    Postgrex.query!(database, "ALTER TABLE work_runs ADD COLUMN IF NOT EXISTS engine text", [])
    Postgrex.query!(database, "UPDATE work_runs SET engine = 'flow' WHERE number = '1'", [])
    assert %{flow: 1, work: ["example/repo#2" <> _ | _]} = look.()

    Postgrex.query!(database, "INSERT INTO schema_migrations VALUES ($1, now())", [@unknown])
    assert %{unknown: [@unknown]} = look.()
  end
end
