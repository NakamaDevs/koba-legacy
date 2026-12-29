defmodule Koba.OutageTest do
  @moduledoc "A database without an answer. See `docs/specs/k46-stay-up-on-a-busy-computer.md`."
  use ExUnit.Case, async: false

  import Koba.AgentFixture, only: [wait_until: 1, wait_until: 2, worktree!: 1, read: 2]

  alias Koba.{AgentFixture, Outage, Repo, Work}
  alias Koba.Work.{Attempts, Run, Server}

  @moduletag timeout: 180_000

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    root = AgentFixture.agents!()
    # The agents work in the other process.
    stop_supervised!(Server)
    %{root: root}
  end

  defp insert!(outage, changes) do
    now = DateTime.utc_now(:second)

    run = %Run{
      id: Ecto.UUID.generate(),
      repository: "example/repo",
      number: "7",
      title: "Search",
      place: "headless",
      mode: "steps",
      clone: Path.join(Application.fetch_env!(:koba, :workspace), "repo"),
      folder: ".worktrees/GH-7-search",
      branch: "feat/GH-7-search",
      started_at: now,
      changed_at: now
    }

    Outage.call(outage, Repo, :insert!, [struct!(run, changes)])
  end

  # A run that did step 1, so step 2 comes next. It is a session of the false `claude`.
  defp step_1!(outage, root, engine) do
    :ok = Outage.call(outage, Koba.Workspace, :read_config, [Path.join(root, "koba.json")])
    run = insert!(outage, engine: engine)
    worktree!(run)
    done = %{"result" => "done", "summary" => "Good.", "decisions" => []}
    fields = [state: "done", handoff: done, finished_at: DateTime.utc_now(:second)]
    {:ok, _} = Outage.call(outage, Attempts, :start, [run, [], 1, "program", fields])
    run
  end

  defp tasks(outage), do: Outage.call(outage, Process, :whereis, [Koba.Tasks.Server])
  defp server(outage), do: Outage.call(outage, Process, :whereis, [Server])
  defp steps(outage, run), do: Outage.call(outage, Attempts, :list, [run])
  defp get(outage, run), do: Outage.call(outage, Work, :get, [run.id])

  # Longer than many tries, each with a time-out of 0.3 seconds.
  defp outage(outage) do
    Outage.stop(outage)
    wait_until(fn -> Outage.call(outage, Koba.Database, :down?, []) end)
    Process.sleep(4_000)
  end

  defp back(outage) do
    Outage.back(outage)
    wait_until(fn -> not Outage.call(outage, Koba.Database, :down?, []) end)
  end

  for engine <- ["runner", "flow"] do
    test "K46-AC1 K46-AC2 Koba stays, and a step that ends in the outage goes on (#{engine})", %{
      root: root
    } do
      outage = Outage.start!()
      # Step 2 works until this file is gone.
      File.write!(Path.join(root, "hold"), "")
      run = step_1!(outage, root, unquote(engine))
      :ok = Outage.call(outage, Server, :launch, [run])
      wait_until(fn -> File.exists?(Path.join(root, "claude.steps")) end)
      before = server(outage)
      supervisor = Outage.call(outage, Process, :whereis, [Koba.Supervisor])

      tasks = tasks(outage)
      outage(outage)
      # The tasks look for work in the outage too.
      Outage.call(outage, :erlang, :send, [Koba.Tasks.Server, :tick])
      assert is_map(Outage.call(outage, :sys, :get_state, [Koba.Tasks.Server]))
      assert tasks(outage) == tasks
      # Nothing ended, and a click gets a text.
      assert server(outage) == before
      assert Outage.call(outage, Process, :whereis, [Koba.Supervisor]) == supervisor

      assert {:error, "The database does not answer" <> _} =
               Outage.call(outage, Server, :stop, [run])

      File.rm!(Path.join(root, "hold"))
      Process.sleep(1_500)
      assert read(root, "claude.steps") == "2\n"

      back(outage)
      wait_until(fn -> length(steps(outage, run)) > 2 end)
      assert server(outage) == before

      assert [%{step: 1}, %{step: 2, state: "done", attempt: 1}, %{step: 3} | _] =
               steps(outage, run)

      assert get(outage, run).finished_at == nil
      assert root |> read("claude.steps") |> String.split() |> Enum.count(&(&1 == "2")) == 1
    end
  end

  for engine <- ["runner", "flow"] do
    test "K46-AC2 a run that starts in the outage starts one time after it (#{engine})", %{
      root: root
    } do
      outage = Outage.start!()
      run = step_1!(outage, root, unquote(engine))
      File.write!(Path.join(root, "hold"), "")
      outage(outage)
      :ok = Outage.call(outage, Server, :launch, [run])
      Process.sleep(1_500)
      refute File.exists?(Path.join(root, "claude.steps"))

      back(outage)
      wait_until(fn -> File.exists?(Path.join(root, "claude.steps")) end)
      File.rm!(Path.join(root, "hold"))
      wait_until(fn -> length(steps(outage, run)) > 2 end)
      assert [%{step: 1}, %{step: 2, attempt: 1}, %{step: 3, attempt: 1} | _] = steps(outage, run)
      assert root |> read("claude.steps") |> String.split() |> Enum.count(&(&1 == "2")) == 1
    end
  end

  test "K46-AC3 a start without the database" do
    outage = Outage.start!(up?: false)
    assert is_pid(server(outage))
    Process.sleep(3_000)
    assert is_pid(Outage.call(outage, Process, :whereis, [Koba.Supervisor]))
    before = server(outage)

    back(outage)
    # Koba did the work of its start, and the tasks also started.
    wait_until(fn -> Outage.call(outage, :sys, :get_state, [Server]).started? end)
    wait_until(fn -> Outage.call(outage, Process, :whereis, [Koba.Tasks.Server]) != nil end)
    assert server(outage) == before
  end

  defp there?(outage, name), do: is_pid(Outage.call(outage, Process, :whereis, [name]))

  test "K46-AC3 K51 Koba waits for the database before its first part, and then all starts" do
    outage = Outage.start!(up?: false, koba: :own)
    Process.sleep(3_000)
    assert there?(outage, Koba.Supervisor)
    # Koba does not know yet if it is alone, so no part works.
    refute there?(outage, Koba.Jido)
    refute there?(outage, Server)

    Outage.back(outage)
    # The connection of `Koba.Alone` can wait 30 seconds before its next try.
    wait_until(fn -> there?(outage, Koba.Jido) and there?(outage, Server) end, 4_000)
  end

  test "K46-AC3 a server starts without the database, and Jido comes later" do
    outage = Outage.start!(up?: false, koba: :server)
    assert there?(outage, Koba.Supervisor)
    assert there?(outage, Koba.Work.Programs)
    Process.sleep(1_500)
    assert there?(outage, Koba.Supervisor)
    refute there?(outage, Koba.Jido)

    Outage.back(outage)
    wait_until(fn -> there?(outage, Koba.Jido) end)
  end
end
