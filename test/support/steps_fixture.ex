defmodule Koba.StepsFixture do
  @moduledoc """
  A ticket that gives all its evidence, with a run that did steps 1 to 5. Koba can stop and start in the
  middle of a step. The other programs are in `Koba.AgentFixture`.
  """

  import ExUnit.Callbacks
  import Koba.AgentFixture
  import Koba.GitFixture, only: [git!: 2]

  alias Ecto.Adapters.SQL.Sandbox
  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Server, Steps}

  @doc """
  Committed writes, and the pool of the real Koba in place of the sandbox. In the sandbox, a process keeps its
  connection until it ends. Two runs that start again at the same time then need more connections than there
  are, and each one waits for the other. The real pool takes a connection back after each query. All tables of
  the test database are empty at the start and at the end.
  """
  def committed! do
    config = Application.fetch_env!(:koba, Repo)
    pool!(Keyword.put(config, :pool, DBConnection.ConnectionPool))

    on_exit(fn ->
      # The pool is the real one here, so the sandbox has no mode to set. A test can end while the pool is
      # down, and then it starts again. The usual answer is that it works already.
      _ = Supervisor.restart_child(Koba.Supervisor, Repo)
      empty!()
      pool!(config)
      Sandbox.mode(Repo, :manual)
    end)

    empty!()
  end

  # The old pool ends first, so this run never has more connections than its limit.
  defp pool!(config) do
    :ok = Supervisor.terminate_child(Koba.Supervisor, Repo)
    Application.put_env(:koba, Repo, config)
    {:ok, _} = Supervisor.restart_child(Koba.Supervisor, Repo)
  end

  defp empty! do
    "koba_test" <> _ = Repo.config()[:database]

    %{rows: rows} =
      Repo.query!(
        "select quote_ident(tablename) from pg_tables " <>
          "where schemaname = 'public' and tablename <> 'schema_migrations'"
      )

    Repo.query!("truncate #{Enum.map_join(rows, ", ", &hd/1)} restart identity")
  end

  @doc "Turns durable steps on. The end of the test gives the setting its earlier value."
  def durable_steps! do
    before = Application.get_env(:koba, :durable_steps)
    Application.put_env(:koba, :durable_steps, true)
    on_exit(fn -> Application.put_env(:koba, :durable_steps, before) end)
  end

  @doc "The workspace, with durable steps."
  def durable! do
    durable_steps!()
    root = agents!()

    for folder <- ["source", "workspace/repo"],
        {key, value} <- [
          {"user.name", "Synthetic"},
          {"user.email", "synthetic@example.test"},
          {"commit.gpgsign", "false"},
          {"receive.denyCurrentBranch", "ignore"}
        ],
        do: git!(Path.join(root, folder), ["config", key, value])

    program!(root, "mise", """
    echo "$*" >> "#{root}/mise.log"
    while [ -e "#{root}/hold.mise" ]; do sleep 0.05; done
    """)

    program!(root, "gh", """
    echo "$*" >> "#{root}/gh.log"
    case "$*" in
      "release view"*) [ -e "#{root}/released" ] ;;
      "release create"*) echo "$*" >> "#{root}/released" ;;
    esac
    """)

    Repo.insert!(%Koba.Tasks.Catalog{
      repository: "example/repo",
      tasks: [%{"name" => "checks", "code" => "", "depends" => []}]
    })

    root
  end

  defp program!(root, name, text) do
    path = Path.join(root, "bin/#{name}")
    File.write!(path, "#!/bin/sh\n" <> text)
    File.chmod!(path, 0o755)
  end

  def handoff!(root, step, changes) do
    handoff = Map.merge(%{result: "done", summary: "Step #{step} is good."}, changes)
    File.write!(Path.join(root, "handoff.#{step}"), Jason.encode!(handoff))
  end

  @doc "A run that did steps 1 to 5. Koba pushes to the main branch, and steps 13, 14, 19, and 20 do nothing."
  def middle!(root, place \\ "headless", files \\ %{}) do
    handoff!(root, 3, %{
      criteria: [%{id: "K1-AC1", text: "It finds a link"}],
      files: ["docs/spec.md"]
    })

    handoff!(root, 5, %{files: ["lib/link.ex", "test/link_test.exs", "CHANGELOG.md"]})

    File.write!(
      Path.join(root, "do.7"),
      "mkdir -p lib test; echo code > lib/link.ex; echo K1-AC1 > test/link_test.exs"
    )

    handoff!(root, 7, %{
      files: ["lib/link.ex", "test/link_test.exs"],
      evidence: [%{criterion: "K1-AC1", test: "test/link_test.exs"}]
    })

    instructions!(root, Map.merge(%{".koba/steps/12.md" => "Program: koba:push-main"}, files))
    for step <- [13, 14, 19, 20], do: :ok = Steps.save("example/repo", step, "Nothing", true)
    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(%Work.Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "7",
        title: "Search",
        place: place,
        mode: "steps",
        engine: "flow",
        clone: Path.join(root, "workspace/repo"),
        folder: ".worktrees/GH-7-search",
        branch: "feat/GH-7-search",
        started_at: now,
        changed_at: now
      })

    worktree!(run)

    for step <- [1, 2, 3, 5], reduce: [] do
      attempts ->
        file = Path.join(root, "handoff.#{step}")
        text = if File.exists?(file), do: File.read!(file), else: ~s({"summary": "Good."})
        handoff = Map.merge(%{"result" => "done", "decisions" => []}, Jason.decode!(text))
        fields = [state: "done", handoff: handoff, finished_at: now]
        {:ok, attempt} = Attempts.start(run, attempts, step, "claude", fields)
        attempts ++ [attempt]
    end

    run
  end

  def launch!(run) do
    :ok = Server.launch(run)
    run
  end

  @doc "Ends all processes of Koba for the steps, in the order of a stop."
  def off! do
    _ = :sys.get_state(Server)
    stop_supervised!(Server)
    stop_supervised!(Koba.Work.Programs)
    stop_supervised!(Koba.Jido)
    :ok
  end

  def on! do
    start_supervised!(Koba.Jido)
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    start_supervised!({Server, tick: nil})
    :ok
  end

  def steps(run), do: for(a <- Attempts.list(run), do: {a.step, a.kind, a.state})

  def ended(run),
    do: wait_for(run.id, &(&1.finished_at != nil or (&1.state == "waits" and &1.step == 20)))

  def lines(root, name) do
    case File.read(Path.join(root, name)) do
      {:ok, text} -> String.split(text, "\n", trim: true)
      _ -> []
    end
  end

  @doc "The folders of the programs of the newest attempt."
  def processes(run) do
    attempt = List.last(Attempts.list(run))
    Path.wildcard(Path.join([Work.home(), ".koba/runs", run.id, attempt.id, "process/*"]))
  end
end
