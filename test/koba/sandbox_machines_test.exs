defmodule Koba.SandboxMachinesTest do
  @moduledoc """
  The virtual machine of a ticket. See `docs/specs/k118-machine-for-each-ticket.md`.

  No test starts a machine: a function of the test takes the place of the programs `tart` and `smolvm`.
  """
  use Koba.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Koba.ApiFixture, only: [home!: 0]

  alias Koba.Api.Actions
  alias Koba.Repo
  alias Koba.Sandbox.{Comparisons, Engine, Hosts, Images, Machines, Smolvm, Tart, TicketMachine}
  alias Koba.Work
  alias Koba.Work.Environment

  setup do
    home = home!()
    owner = self()
    {:ok, machines} = Agent.start_link(fn -> %{} end)

    # A false Tart: it keeps the machines in memory, and sends each command to the test.
    runner = fn words, options ->
      send(owner, {:command, words, options})

      case words do
        ["tart", "clone", "bad-image", _name] ->
          {"no such image", 1}

        ["tart", "clone", _image, name] ->
          Agent.update(machines, &Map.put(&1, name, false))
          {"", 0}

        ["tart", "set" | _] ->
          {"", 0}

        ["perl", "-MPOSIX", "-e", _script, _log, "tart", "run" | rest] ->
          Agent.update(machines, &Map.put(&1, List.last(rest), true))
          {"", 0}

        ["tart", "exec", name, "true"] ->
          if Agent.get(machines, & &1[name]), do: {"", 0}, else: {"not running", 1}

        # The numbers of the guest: the used memory, and the used disk.
        ["tart", "exec", _name, "sh", "-c", "free -b" <> _] ->
          {"250000000\n", 0}

        ["tart", "exec", _name, "sh", "-c", "df -B1" <> _] ->
          {"4000000000\n", 0}

        ["tart", "exec", "-i", _name, "sh", "-c", "tar " <> _] ->
          send(owner, {:files, options[:input] && File.exists?(options[:input])})
          {"", 0}

        ["tart", "exec" | rest] ->
          {"ran " <> Enum.join(rest, " "), 0}

        ["tart", "stop", name] ->
          Agent.update(machines, &Map.replace(&1, name, false))
          {"", 0}

        ["tart", "delete", name] ->
          Agent.update(machines, &Map.delete(&1, name))
          {"", 0}

        ["tart", "list" | _] ->
          rows =
            for {name, running} <- Agent.get(machines, & &1),
                do: %{"Name" => name, "Running" => running, "Size" => 2, "Source" => "local"}

          {Jason.encode!([%{"Name" => "other", "Running" => true, "Size" => 9} | rows]), 0}
      end
    end

    before = Map.new(~w(tart_installed tart_runner work_databases machine_image)a, &{&1, env(&1)})
    Application.put_env(:koba, :tart_installed, true)
    Application.put_env(:koba, :tart_runner, runner)
    Application.put_env(:koba, :tart_wait, 1)
    # No test drops a database of a real server.
    Application.put_env(:koba, :work_databases, [])

    on_exit(fn ->
      Application.delete_env(:koba, :tart_wait)

      for {name, value} <- before do
        if value == nil,
          do: Application.delete_env(:koba, name),
          else: Application.put_env(:koba, name, value)
      end
    end)

    %{home: home, machines: machines}
  end

  defp env(name), do: Application.get_env(:koba, name)
  defp row(slot), do: Repo.get(Environment, slot)

  test "K118-AC1 a new machine has a line, a clone of the image, its limits, and its own session" do
    assert Machines.engine() == "tart"
    assert {:ok, row} = Machines.create("example/repo", "118", memory_mib: 1024, cpu: 2)
    name = Machines.machine(row)
    assert name == "koba-repo-118-1"
    assert Engine.name?(name)

    assert %{engine: "tart", state: "ready", memory_mib: 1024, repository: "example/repo"} =
             row(row.slot)

    assert_receive {:command, ["tart", "clone", "ghcr.io/cirruslabs/ubuntu:latest", ^name], _}
    assert_receive {:command, ["tart", "set", ^name, "--cpu", "2", "--memory", "1024"], _}
    # The machine starts in a new session, without a window and without a folder of the owner.
    assert_receive {:command, ["perl", "-MPOSIX", "-e", script, log, "tart", "run" | flags], _}
    assert script =~ "setsid"
    assert log =~ ".koba/machines/#{name}.log"
    assert "--no-graphics" in flags
    refute Enum.any?(flags, &String.starts_with?(&1, "--dir"))
    assert_receive {:command, ["tart", "exec", ^name, "true"], _}

    assert [%{engine: "tart", state: "ready", running: true, disk_bytes: 2_000_000_000}] =
             Machines.list()
  end

  test "K118-AC2 a command, sleep, wake by a command, and removal" do
    {:ok, %{slot: slot} = row} = Machines.create("example/repo", "118")
    name = Machines.machine(row)

    assert {:ok, "ran " <> words, 0} = Machines.command(slot, ["uname", "-r"])
    assert words == "#{name} uname -r"
    assert %{state: "ready", used_at: %DateTime{}} = row(slot)

    assert {:ok, %{state: "sleeps"}} = Machines.sleep(slot)
    assert_receive {:command, ["tart", "stop", ^name], _}
    assert [%{state: "sleeps", running: false}] = Machines.list()

    # A step wakes the machine.
    assert {:ok, _, 0} = Machines.command(slot, ["true"])
    assert [%{state: "ready", running: true}] = Machines.list()

    assert {:ok, %{state: "sleeps"}} = Machines.sleep(slot)
    assert {:ok, %{state: "ready"}} = Machines.wake(slot)

    assert :ok = Machines.remove(slot)
    assert_receive {:command, ["tart", "delete", ^name], _}
    assert row(slot) == nil
    assert Machines.list() == []
    assert {:error, "Koba has no environment" <> _} = Machines.sleep(slot)
  end

  test "K118-AC3 two machines of one ticket have different names and the same ports and database" do
    {:ok, one} = Machines.create("example/repo", "118")
    {:ok, two} = Machines.create("example/repo", "118")
    assert Machines.machine(one) != Machines.machine(two)
    assert {one.port, one.database} == {two.port, two.database}
  end

  test "K118-AC4 a failed start leaves no line and no machine", %{machines: machines} do
    Application.put_env(:koba, :machine_image, "bad-image")

    assert {:error, "Tart could not make the machine (1): no such image"} =
             Machines.create("example/repo", "118")

    assert Repo.aggregate(Environment, :count) == 0
    assert Agent.get(machines, & &1) == %{}
    assert_receive {:command, ["tart", "delete", "koba-repo-118-1"], _}
  end

  test "K118-AC5 without the engine, Koba says so and makes nothing" do
    Application.put_env(:koba, :tart_installed, false)
    assert Machines.engine() == nil
    assert {:error, text} = Machines.create("example/repo", "118")
    assert text =~ "No virtual machine engine is installed"
    assert Repo.aggregate(Environment, :count) == 0
    refute_received {:command, _, _}
    assert Comparisons.engines() == ~w(worktree synthetic)
  end

  test "K118-AC6 the comparisons offer the engine only when it is installed" do
    assert Comparisons.engines() == ~w(worktree synthetic tart)
  end

  test "K118-AC13 a trial of a comparison has its own machine, and the machine goes away", ctx do
    clone = Koba.GitFixture.repository!(Path.join(ctx.home, "clone"), "git@example.test:a/b.git")
    revision = clone |> Koba.GitFixture.git!(["rev-parse", "HEAD"]) |> String.trim()

    conditions =
      Map.merge(Koba.Sandbox.fixture(), %{memory_bytes: 1_073_741_824, cpu: 2, timeout_ms: 60_000})

    trial = %{
      id: String.duplicate("a", 64) <> "-1-control",
      candidate: %{id: "control", patch: "control", engine: "tart"},
      conditions: conditions,
      port: 30_000
    }

    Koba.Sandbox.MachineTrial.prepare(String.duplicate("a", 64), %{
      repository: "example/repo",
      clone: clone,
      sources: %{"control" => revision},
      task: "mise run verify"
    })

    result = Koba.Sandbox.MachineTrial.run(trial)
    assert %{status: :passed, checks: [%{passed: true}, %{passed: true}]} = result
    assert [%{revision: ^revision, folder: nil}] = result.artifacts

    assert %{idle_bytes: 250_000_000, disk_bytes: 0, isolation: 1} = result.measurements

    for name <- ~w(cold_us first_us warm_us sleep_us wake_us)a,
        do: assert(is_integer(result.measurements[name]), "#{name}")

    # The files of the revision go in as a file of the host, and the plan runs in the folder of the guest.
    assert_received {:files, true}

    assert_received {:command,
                     ["tart", "set", "koba-repo-gh-1-1", "--cpu", "2", "--memory", "1024"], _}

    assert_received {:command,
                     [
                       "tart",
                       "exec",
                       "koba-repo-gh-1-1",
                       "sh",
                       "-c",
                       _,
                       "koba",
                       "env",
                       "PORT=30000" | words
                     ], _}

    assert Enum.take(words, -3) == ~w(mise run verify)
    assert_received {:command, ["tart", "stop", "koba-repo-gh-1-1"], _}
    assert Repo.aggregate(Environment, :count) == 0
    assert Agent.get(ctx.machines, & &1) == %{}
  end

  test "K118-AC7 a machine and a temporary folder without a line are found and removed", ctx do
    {:ok, kept} = Machines.create("example/repo", "118")
    Agent.update(ctx.machines, &Map.put(&1, "koba-repo-7-9", true))
    assert [%{name: "koba-repo-7-9", running: true}] = Machines.leftovers()

    assert {:error, _} = Machines.remove_leftover(Machines.machine(kept))
    assert {:error, _} = Machines.remove_leftover("other")
    assert :ok = Machines.remove_leftover("koba-repo-7-9")
    assert Machines.leftovers() == []
    assert Map.keys(Agent.get(ctx.machines, & &1)) == [Machines.machine(kept)]

    # The folder of a line stays. A folder without a line, a file, and a link are not the same.
    root = Path.join([ctx.home, ".koba", "tmp"])
    File.mkdir_p!(Path.join(root, kept.name))
    File.mkdir_p!(Path.join(root, "repo_145_5"))
    File.write!(Path.join([root, "repo_145_5", "file"]), "a")
    File.write!(Path.join(root, "a_file"), "a")
    File.ln_s!(ctx.home, Path.join(root, "a_link"))

    assert [%{name: "repo_145_5", changed_at: %DateTime{}}] = Environment.leftovers()
    assert {:error, _} = Environment.remove_leftover(kept.name)
    assert {:error, _} = Environment.remove_leftover("a_link")
    assert {:error, _} = Environment.remove_leftover("../tmp/repo_145_5")
    assert {:ok, bytes} = Environment.remove_leftover("repo_145_5")
    assert is_integer(bytes)
    refute File.exists?(Path.join(root, "repo_145_5"))
    assert File.dir?(Path.join(root, kept.name))
    assert File.dir?(ctx.home)
    assert Environment.leftovers() == []
  end

  test "K118-AC8 the actions are the fixed messages, and a removal needs confirm" do
    ticket = %{"repository" => "example/repo", "number" => "118"}

    assert {:ok, %{environment: slot, state: "ready", machine: "koba-repo-118-1"}} =
             Actions.run("environment_create", ticket)

    fields = %{"environment" => slot}
    assert {:ok, %{state: "sleeps"}} = Actions.run("environment_sleep", fields)
    assert {:ok, %{state: "ready"}} = Actions.run("environment_wake", fields)
    assert {:error, "needs_confirm", _} = Actions.run("environment_remove", fields)
    assert row(slot)

    assert {:error, "wrong_arguments", _} =
             Actions.run("environment_sleep", %{"environment" => "koba-repo-118-1; rm"})

    assert {:ok, %{removed: true}} =
             Actions.run("environment_remove", Map.put(fields, "confirm", true))

    assert row(slot) == nil
    assert {:error, "not_done", _} = Actions.run("environment_wake", fields)

    assert {:error, "needs_confirm", _} =
             Actions.run("environment_leftover_remove", %{"leftover" => "repo_1_1"})

    assert {:error, "not_done", _} =
             Actions.run("environment_leftover_remove", %{
               "leftover" => "repo_1_1",
               "confirm" => true
             })
  end

  test "K118-AC9 a server makes no machine" do
    Application.put_env(:koba, :server_mode, Koba.ServerFixture.settings())
    on_exit(fn -> Application.delete_env(:koba, :server_mode) end)
    ticket = %{"repository" => "example/repo", "number" => "118"}
    assert {:error, "no_work_here", _} = Actions.run("environment_create", ticket)
    assert {:error, _} = Machines.create("example/repo", "118")
    assert Machines.engine() == nil
    refute_received {:command, _, _}
  end

  test "K118-AC10 the engine refuses a name that is not one of Koba" do
    assert {:error, _} = Tart.remove("ubuntu")
    assert {:error, _} = Tart.create("koba-a b", %{})
    assert {_, 126} = Tart.command("other", ["true"])
    refute_received {:command, _, _}
    assert Enum.map(Tart.list(), & &1.name) == []
  end

  describe "the engine smolvm" do
    setup do
      owner = self()
      {:ok, small} = Agent.start_link(fn -> %{} end)

      # A false smolvm: it keeps the state of each machine in memory, and sends each command to the test.
      runner = fn words, options ->
        send(owner, {:smolvm, words, options})

        case words do
          ["smolvm", "machine", "create", "--name", _name, "--image", "bad-image" | _] ->
            {"image not found", 1}

          ["smolvm", "machine", "create", "--name", name | _] ->
            Agent.update(small, &Map.put(&1, name, "created"))
            {"", 0}

          ["smolvm", "machine", "start", "--name", name] ->
            Agent.update(small, &Map.put(&1, name, "running"))
            {"", 0}

          ["smolvm", "machine", "pause", "--name", name] ->
            Agent.update(small, &Map.replace(&1, name, "paused"))
            {"", 0}

          ["smolvm", "machine", "resume", "--name", name] ->
            if Agent.get(small, & &1[name]) == "paused" do
              Agent.update(small, &Map.replace(&1, name, "running"))
              {"", 0}
            else
              {"no saved execution", 1}
            end

          # A check command of a step that fails.
          [
            "smolvm",
            "machine",
            "exec",
            "--name",
            _name,
            "--",
            "sh",
            "-c",
            _,
            "koba",
            "env" | rest
          ] ->
            if List.last(rest) =~ ~r/fails|checks:setup/,
              do: {"the check failed", 3},
              else: {"passed", 0}

          ["smolvm", "machine", "exec", "--name", name, "--" | rest] ->
            if Agent.get(small, & &1[name]) == "running",
              do: {"ran " <> Enum.join(rest, " "), 0},
              else: {"not running", 1}

          # A file of the host goes into the guest.
          ["smolvm", "machine", "exec", "--name", _name, "-i", "--" | _] ->
            send(owner, {:input, options[:input] && File.exists?(options[:input])})
            {"", 0}

          ["smolvm", "machine", "stop", "--name", name] ->
            Agent.update(small, &Map.replace(&1, name, "stopped"))
            {"", 0}

          # The pack is one file, and a program next to it that Koba does not keep.
          ["smolvm", "pack", "create", "--from-vm", _name, "-o", output] ->
            File.write!(output, "program")
            File.write!(output <> ".smolmachine", String.duplicate("i", 2048))
            {"", 0}

          ["smolvm", "machine", "delete", "--name", name, "--force"] ->
            Agent.update(small, &Map.delete(&1, name))
            {"", 0}

          ["smolvm", "machine", "ls", "--json"] ->
            rows = for {name, state} <- Agent.get(small, & &1), do: %{name: name, state: state}
            {Jason.encode!([%{name: "other", state: "running"} | rows]), 0}

          ["smolvm", "machine", "data-dir", "--name", name] ->
            {"/machines/#{name}\n", 0}

          ["du", "-sk", "/machines/" <> _] ->
            {"3000\t/machines\n", 0}
        end
      end

      Application.put_env(:koba, :smolvm_installed, true)
      Application.put_env(:koba, :smolvm_runner, runner)
      Application.put_env(:koba, :smolvm_wait, 1)

      on_exit(fn ->
        Application.put_env(:koba, :smolvm_installed, false)

        for name <-
              ~w(smolvm_runner smolvm_wait machine_hosts smolvm_image machine_mise machine_wait)a,
            do: Application.delete_env(:koba, name)

        Application.put_env(:koba, :machine_free, %{})
      end)

      Application.put_env(:koba, :machine_mise, "v2026.1.2")

      %{small: small}
    end

    test "K118-AC14 it is the first engine, and a sleep is a pause that a command resumes" do
      assert Machines.engine() == "smolvm"
      assert Machines.engines() == ~w(smolvm tart)
      assert Comparisons.engines() == ~w(worktree synthetic smolvm)

      assert {:ok, %{slot: slot} = row} =
               Machines.create("example/repo", "118", memory_mib: 1024, cpu: 2)

      name = Machines.machine(row)
      assert %{engine: "smolvm", state: "ready", memory_mib: 1024} = row(slot)

      assert_receive {:smolvm,
                      ["smolvm", "machine", "create", "--name", ^name, "--image", "ubuntu:24.04"] ++
                        ["--cpus", "2", "--mem", "1024", "--net"], options}

      # The record of use of smolvm is off, and no folder of the owner goes into the guest.
      assert {"SMOLVM_USAGE", "0"} in options[:env]
      assert_receive {:smolvm, ["smolvm", "machine", "start", "--name", ^name], _}
      assert_receive {:smolvm, ["smolvm", "machine", "exec", "--name", ^name, "--", "true"], _}
      refute_received {:command, ["tart" | _], _}

      assert [%{engine: "smolvm", running: true, disk_bytes: 3_072_000}] = Machines.list()

      assert {:ok, "ran uname -r", 0} = Machines.command(slot, ["uname", "-r"])
      assert {:ok, %{state: "sleeps"}} = Machines.sleep(slot)
      assert_receive {:smolvm, ["smolvm", "machine", "pause", "--name", ^name], _}
      assert [%{state: "sleeps", running: false}] = Machines.list()

      # A step wakes the machine, and its programs go on.
      assert {:ok, _, 0} = Machines.command(slot, ["true"])
      assert_receive {:smolvm, ["smolvm", "machine", "resume", "--name", ^name], _}
      refute_received {:smolvm, ["smolvm", "machine", "start", "--name", ^name], _}

      assert :ok = Machines.remove(slot)
      assert_receive {:smolvm, ["smolvm", "machine", "delete", "--name", ^name, "--force"], _}
      assert row(slot) == nil
      assert Machines.leftovers() == []
    end

    test "K118-AC15 the guest reaches only the hosts of the list" do
      Application.put_env(:koba, :machine_hosts, ["example.com", "bad host", "--net"])
      assert {:ok, _} = Machines.create("example/repo", "118")
      assert_receive {:smolvm, ["smolvm", "machine", "create" | words], _}
      assert Enum.take(words, -2) == ["--allow-host", "example.com"]
      refute "--net" in words
      refute "bad host" in words

      # An empty list gives no network.
      Application.put_env(:koba, :machine_hosts, [])
      assert {:ok, _} = Machines.create("example/repo", "118")
      assert_receive {:smolvm, ["smolvm", "machine", "create" | words], _}
      assert List.last(words) == "2048"
    end

    test "K118-AC16 a machine stays with the engine that made it", ctx do
      Application.put_env(:koba, :smolvm_installed, false)
      {:ok, old} = Machines.create("example/repo", "118")
      assert old.engine == "tart"
      Application.put_env(:koba, :smolvm_installed, true)
      {:ok, new} = Machines.create("example/repo", "118")
      assert new.engine == "smolvm"

      assert {:ok, "ran koba-repo-118-1 uname", 0} = Machines.command(old.slot, ["uname"])
      assert {:ok, %{state: "sleeps"}} = Machines.sleep(old.slot)
      assert_receive {:command, ["tart", "stop", "koba-repo-118-1"], _}

      assert Enum.sort(Enum.map(Machines.list(), &{&1.engine, &1.running})) ==
               [{"smolvm", true}, {"tart", false}]

      # A machine without a line is found in each engine, and its engine removes it.
      Agent.update(ctx.machines, &Map.put(&1, "koba-repo-7-9", true))
      Agent.update(ctx.small, &Map.put(&1, "koba-repo-8-9", "paused"))

      assert [{"smolvm", "koba-repo-8-9"}, {"tart", "koba-repo-7-9"}] =
               Enum.map(Machines.leftovers(), &{&1.engine, &1.name})

      assert :ok = Machines.remove_leftover("koba-repo-8-9")
      assert :ok = Machines.remove_leftover("koba-repo-7-9")
      assert Machines.leftovers() == []
      assert :ok = Machines.remove(old.slot)
      assert :ok = Machines.remove(new.slot)
      assert Agent.get(ctx.machines, & &1) == %{}
      assert Agent.get(ctx.small, & &1) == %{}

      # Without its program, Koba keeps the line and says why.
      {:ok, kept} = Machines.create("example/repo", "118")
      Application.put_env(:koba, :smolvm_installed, false)
      assert {:error, "Its engine is not installed" <> _} = Machines.sleep(kept.slot)
      assert row(kept.slot)
    end

    test "K118-AC17 a failed start leaves no line and no machine, and a wrong name does nothing",
         ctx do
      Application.put_env(:koba, :smolvm_image, "bad-image")

      assert {:error, "smolvm could not make the machine (1): image not found"} =
               Machines.create("example/repo", "118")

      assert Repo.aggregate(Environment, :count) == 0
      assert Agent.get(ctx.small, & &1) == %{}

      assert_receive {:smolvm, ["smolvm", "machine", "delete", "--name", "koba-repo-118-1" | _],
                      _}

      assert {:error, _} = Smolvm.remove("ubuntu")
      assert {:error, _} = Smolvm.create("koba-a b", %{})
      assert {_, 126} = Smolvm.command("other", ["true"])
      assert Enum.map(Smolvm.list(), & &1.name) == []
    end

    # A repository with the files that decide its image.
    defp project!(ctx) do
      clone =
        Koba.GitFixture.repository!(Path.join(ctx.home, "project"), "git@example.test:a/b.git")

      File.write!(Path.join(clone, "mise.toml"), """
      [tools]
      # The tools of the checks.
      elixir = "1.19.5-otp-28"
      erlang = "28.4.1"

      [tasks.verify]
      run = "mix test"
      """)

      File.write!(
        Path.join(clone, "mise.lock"),
        "[[tools.elixir]]\nversion = \"1.19.5-otp-28\"\n"
      )

      File.write!(Path.join(clone, "compose.yaml"), """
      name: example
      services:
        postgres:
          image: postgres:18-alpine
          environment:
            POSTGRES_USER: postgres
            POSTGRES_PASSWORD: secret_1
          ports: ["127.0.0.1:54391:5432"]
        # Only for the tests.
        postgres-test:
          image: "postgres:18-alpine"
          environment:
            POSTGRES_PASSWORD: $PASSWORD
          ports:
            - "54392:5432"
        cache:
          image: redis:8
          ports: ["6379:6379"]
      volumes:
        pgdata:
      """)

      commit!(clone, "the tools")
    end

    defp commit!(clone, message) do
      Koba.GitFixture.git!(clone, ["add", "-A"])
      Koba.GitFixture.git!(clone, ["commit", "-q", "-m", message])
      {clone, Koba.GitFixture.git!(clone, ["rev-parse", "HEAD"])}
    end

    defp run!(clone, number \\ "118") do
      now = DateTime.utc_now(:second)

      Repo.insert!(%Koba.Work.Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: number,
        title: "Synthetic #{number}",
        place: "headless",
        mode: "steps",
        clone: clone,
        folder: ".",
        branch: "main",
        state: "working",
        started_at: now,
        changed_at: now
      })
    end

    defp attempt(step \\ 9),
      do: %{id: Ecto.UUID.generate(), step: step, kind: "program", proof: nil, limit: 60}

    defp flush do
      receive do
        {:smolvm, _, _} -> flush()
        {:input, _} -> flush()
      after
        0 -> :ok
      end
    end

    test "K118-AC18 Koba builds the image of a repository one time for its inputs", ctx do
      {clone, revision} = project!(ctx)
      # The build has the open network, also with a list of hosts for the machines.
      Application.put_env(:koba, :machine_hosts, ["hex.pm"])

      assert {:ok, inputs} = Images.inputs(clone, revision)
      assert inputs.tools == "elixir = \"1.19.5-otp-28\"\nerlang = \"28.4.1\""

      # A password that is not a plain word gives the default.
      assert inputs.postgres == [
               %{version: "18", port: 54_391, user: "postgres", password: "secret_1"},
               %{version: "18", port: 54_392, user: "postgres", password: "postgres"}
             ]

      assert {:ok, %{built: true, bytes: 2048, machine_bytes: 3_072_000} = image} =
               Images.ensure("example/repo", clone, revision)

      key = Images.key(inputs)
      build = "koba-image-" <> key
      assert image.name == "example-repo-" <> key
      assert image.file == Path.join(Images.root(), image.name <> ".smolmachine")
      assert File.exists?(image.file)
      # The program that smolvm writes next to the image does not stay.
      refute File.exists?(Path.join(Images.root(), image.name))

      assert_receive {:smolvm,
                      ["smolvm", "machine", "create", "--name", ^build, "--image", "ubuntu:24.04"] ++
                        ["--cpus", "4", "--mem", "4096", "--net"], _}

      assert_receive {:input, true}

      assert_receive {:smolvm,
                      ["smolvm", "machine", "exec", "--name", ^build, "--", "sh", "-c", script],
                      _}

      assert script =~ "MISE_VERSION=v2026.1.2 "
      assert script =~ "postgresql-18\n"
      assert script =~ "pg_createcluster 18 p54392 --port 54392"
      assert script =~ "ALTER USER postgres PASSWORD 'secret_1'"
      assert script =~ "mise install"
      # The tools belong to the user of the checks, and Git is not the old one of the base image.
      assert script =~ "useradd --create-home --shell /bin/sh koba"
      assert script =~ ~r/^koba-user sh -eu <<'KOBA'\n(?:.*\n)*?mise install\n/m
      assert script =~ "git-core/ppa"
      refute script =~ "PASSWORD '$"
      assert_receive {:smolvm, ["smolvm", "machine", "stop", "--name", ^build], _}
      assert_receive {:smolvm, ["smolvm", "pack", "create", "--from-vm", ^build, "-o", _], _}
      assert_receive {:smolvm, ["smolvm", "machine", "delete", "--name", ^build, "--force"], _}
      assert Agent.get(ctx.small, & &1) == %{}
      assert [%{name: name, repository: "example/repo", bytes: 2048}] = Images.list()
      flush()

      # The same inputs build nothing. A change of a task is not a change of the tools.
      File.write!(Path.join(clone, "mise.toml"), """
      [tools]
      elixir = "1.19.5-otp-28"
      erlang = "28.4.1"

      [tasks.verify]
      run = "mix test --trace"
      """)

      {clone, later} = commit!(clone, "a task")
      assert {:ok, %{built: false, name: ^name}} = Images.ensure("example/repo", clone, later)
      refute_received {:smolvm, ["smolvm", "machine", "create" | _], _}

      # A new tool is a new input, so Koba builds a second image.
      File.write!(Path.join(clone, "mise.toml"), "[tools]\nelixir = \"1.20.0\"\n")
      {clone, newest} = commit!(clone, "a tool")
      assert {:ok, %{built: true, name: other}} = Images.ensure("example/repo", clone, newest)
      assert other != name
      assert length(Images.list()) == 2

      # The removal is an action, and it needs confirm.
      assert {:error, "needs_confirm", _} =
               Actions.run("environment_image_remove", %{"image" => other})

      assert {:ok, %{removed: true, recovered_bytes: 2048}} =
               Actions.run("environment_image_remove", %{"image" => other, "confirm" => true})

      assert [%{name: ^name}] = Images.list()

      assert {:error, "not_done", _} =
               Actions.run("environment_image_remove", %{"image" => "../x", "confirm" => true})

      # Without mise.toml, a repository has no image.
      File.rm!(Path.join(clone, "mise.toml"))
      {clone, none} = commit!(clone, "no tools")

      assert {:error, "The revision has no mise.toml" <> _} =
               Images.ensure("example/repo", clone, none)
    end

    test "K118-AC19 K118-AC27 a machine from the image has only the hosts of a list", ctx do
      {clone, revision} = project!(ctx)
      Application.put_env(:koba, :machine_hosts, ["hex.pm"])
      assert {:ok, image} = Images.ensure("example/repo", clone, revision)
      flush()

      assert {:ok, row} = Machines.create("example/repo", "118", image: image)
      name = Machines.machine(row)
      file = image.file

      assert_receive {:smolvm,
                      ["smolvm", "machine", "create", "--name", ^name, "--from", ^file] ++
                        ["--cpus", "2", "--mem", "2048", "--allow-host", "hex.pm"], _}

      refute_received {:smolvm, ["smolvm", "machine", "create", "--name", ^name, "--image" | _],
                       _}

      # The list of the repository in koba.json comes first. An empty list there gives no network.
      assert {:error, "example/repo: machine_hosts must be a list of names of hosts"} =
               config(["bad host"])

      {:ok, config} = config(["repo.hex.pm"])
      file = Path.join(ctx.home, "koba.json")
      File.write!(file, Koba.Config.encode(config))
      assert File.read!(file) =~ ~s("machine_hosts": [)
      assert :ok = Koba.Workspace.read_config(file)
      assert Hosts.of("Example/Repo") == ["repo.hex.pm"]
      assert Hosts.of("example/other") == ["hex.pm"]
      Application.delete_env(:koba, :machine_hosts)
      assert Hosts.of("example/other") == Hosts.default()
      assert "release-assets.githubusercontent.com" in Hosts.default()

      assert {:ok, _} = Machines.create("example/repo", "119", image: image)
      assert_receive {:smolvm, ["smolvm", "machine", "create" | words], _}
      assert Enum.take(words, -4) == ["--mem", "2048", "--allow-host", "repo.hex.pm"]
    end

    defp config(hosts) do
      Koba.Config.normalize(%{
        "schema_version" => 1,
        "repositories" => [%{"repository" => "example/repo", "machine_hosts" => hosts}]
      })
    end

    test "K118-AC20 a trial of a comparison runs in a machine from the image", ctx do
      {clone, revision} = project!(ctx)
      key = String.duplicate("c", 64)

      trial = %{
        id: key <> "-1-control",
        candidate: %{id: "control", patch: "control", engine: "smolvm"},
        conditions: Map.merge(Koba.Sandbox.fixture(), %{cpu: 2, timeout_ms: 60_000}),
        port: 30_000
      }

      Koba.Sandbox.MachineTrial.prepare(key, %{
        repository: "example/repo",
        clone: clone,
        sources: %{"control" => revision},
        task: "mise run verify"
      })

      # The image is ready before the first trial starts.
      assert [%{repository: "example/repo"} = image] = Images.list()
      flush()

      result = Koba.Sandbox.MachineTrial.run(trial)
      assert %{status: :passed, checks: [%{passed: true}, %{passed: true}]} = result
      assert result.image.name == image.name
      file = image.file

      assert_received {:smolvm,
                       ["smolvm", "machine", "create", "--name", name, "--from", ^file | _], _}

      # The revision goes in with its history, and the services start before the plan.
      assert_received {:smolvm,
                       [
                         "smolvm",
                         "machine",
                         "exec",
                         "--name",
                         ^name,
                         "-i",
                         "--",
                         "sh",
                         "-c",
                         user,
                         "koba",
                         "sh",
                         "-c",
                         guest
                       ] ++
                         ["koba", ^revision], _}

      # The user of the checks owns the revision, and not `root`.
      assert user =~ ~s(exec koba-user "$@")
      assert guest =~ "git index-pack --stdin"
      assert_received {:input, true}

      assert_received {:smolvm,
                       [
                         "smolvm",
                         "machine",
                         "exec",
                         "--name",
                         ^name,
                         "--",
                         "sh",
                         "-lc",
                         services
                       ], _}

      assert services =~ "koba-services"
      assert Repo.aggregate(Environment, :count) == 0
      assert Agent.get(ctx.small, & &1) == %{}
    end

    test "K118-AC21 the checks of step 9 run in the machine of the ticket", ctx do
      {clone, revision} = project!(ctx)
      run = run!(clone)
      programs = [{".", "mix format --check-formatted"}, {"apps/web", "npm test"}]
      input = %{step: 9}

      # Without the setting, nothing changes, and no machine starts.
      assert Machines.settings().checks == "host"
      assert TicketMachine.checks(run, attempt(), programs, input) == :host
      refute_received {:smolvm, _, _}

      assert {:ok, %{checks: "machine"}} =
               Actions.run("environment_settings", %{"checks" => "machine"})

      # Only the check programs of step 9 go to a machine. A started program does not start again.
      assert TicketMachine.checks(run, attempt(8), programs, input) == :host
      launched = %{attempt() | proof: %{"program_launch" => %{}}}
      assert TicketMachine.checks(run, launched, programs, input) == :host
      assert TicketMachine.checks(%{run | server: "studio"}, attempt(), programs, input) == :host
      refute_received {:smolvm, _, _}

      assert {:machine, %{step: 9, workflow: %{mode: "machine"}, recorded: rows}} =
               TicketMachine.checks(run, attempt(), programs, input)

      assert [
               %{folder: ".", program: "mix format --check-formatted", status: 0} = first,
               %{folder: "apps/web", program: "npm test", status: 0}
             ] = rows

      assert %{commit: ^revision, place: "machine", attempt: 1, output: ""} = first

      # One machine of the ticket, from the image, with the run. It sleeps after the step.
      assert [%{slot: slot, state: "sleeps", number: "118"} = row] = Repo.all(Environment)
      assert row.run_id == run.id
      name = Machines.machine(row)
      assert [%{file: file}] = Images.list()

      assert_received {:smolvm,
                       ["smolvm", "machine", "create", "--name", ^name, "--from", ^file] ++
                         ["--cpus", "4", "--mem", "4096", "--allow-host", "hex.pm" | hosts], _}

      # Without a list, the machine has the default list, and never the open network.
      assert ["hex.pm" | Enum.reject(hosts, &(&1 == "--allow-host"))] == Hosts.default()
      refute "--net" in hosts

      assert_received {:smolvm,
                       ["smolvm", "machine", "exec", "--name", ^name, "--", "sh", "-c", user] ++
                         ["koba", "env", "MISE_YES=1", "NO_COLOR=1", "sh", "-lc", _, "koba"] ++
                         ["apps/web", "npm test"], _}

      # A check does not run as `root`.
      assert user =~ ~s(exec koba-user "$@")

      assert_received {:smolvm, ["smolvm", "machine", "pause", "--name", ^name], _}
      assert Work.get(run.id).message == "Koba runs 2 checks in the machine #{name}."
      flush()

      # The next step of the ticket wakes the same machine. A failed check has its status and its output.
      Work.update(run, state: "failed", finished_at: DateTime.utc_now(:second))
      later = run!(clone)

      assert {:machine, %{recorded: [%{status: 3, output: "the check failed"}, %{status: 0}]}} =
               TicketMachine.checks(later, attempt(), [{".", "sh fails"}, {".", "true"}], input)

      assert_received {:smolvm, ["smolvm", "machine", "resume", "--name", ^name], _}
      refute_received {:smolvm, ["smolvm", "machine", "create" | _], _}
      assert [%{slot: ^slot, state: "sleeps"} = row] = Repo.all(Environment)
      assert row.run_id == later.id

      # Nothing works without the setup, so the other checks do not start.
      assert {:machine,
              %{recorded: [%{status: 3}, %{skipped: true, program: "mise run checks:test"}]}} =
               TicketMachine.checks(later, attempt(), [{".", "koba:checks"}], %{
                 checks: ["checks:setup", "checks:test"]
               })

      # A change without a commit is not in the machine, so the checks run on the computer of Koba.
      File.write!(Path.join(clone, "file.txt"), "changed")
      assert TicketMachine.checks(later, attempt(), programs, input) == :host
      assert Work.get(later.id).message =~ "The worktree has changes without a commit."
    end

    test "K118-AC22 the end of a ticket removes its machine and its line", ctx do
      {clone, _revision} = project!(ctx)
      Work.save_setting(checks_place: "machine")
      run = run!(clone)
      other = run!(clone, "119")
      assert {:machine, _} = TicketMachine.checks(run, attempt(), [{".", "true"}], %{})
      assert {:machine, _} = TicketMachine.checks(other, attempt(), [{".", "true"}], %{})
      # A machine of the button is not the machine of the steps of a ticket.
      assert {:ok, button} = Machines.create("example/repo", "118")
      assert [first, second, _] = Repo.all(from(e in Environment, order_by: e.slot))
      name = Machines.machine(first)
      flush()

      # A failure is not the end: the owner can continue the ticket, and its build files are there.
      Work.update(run, state: "failed", message: "A check failed.")
      assert row(first.slot)

      Work.update(run, state: "done", finished_at: DateTime.utc_now(:second))
      assert row(first.slot) == nil
      assert_received {:smolvm, ["smolvm", "machine", "delete", "--name", ^name, "--force"], _}
      assert row(second.slot)
      assert row(button.slot)

      Work.update(other, state: "stopped", finished_at: DateTime.utc_now(:second))
      assert row(second.slot) == nil
      assert Map.keys(Agent.get(ctx.small, & &1)) == [Machines.machine(button)]
      assert Machines.leftovers() == []
    end

    test "K118-AC23 without the memory or the disk, Koba makes no machine, and the ticket waits",
         ctx do
      {clone, _revision} = project!(ctx)
      owner = self()
      assert %{memory_reserve: 4096, disk_reserve: 10_240} = Machines.settings()

      Application.put_env(:koba, :machine_free, %{memory_free: 6000, disk_free: 50_000})

      assert {:error, "Koba waits for free memory: the computer has 6000 MiB" <> _ = text} =
               Machines.create("example/repo", "118")

      assert text =~ "needs 6144 MiB with the reserve"
      assert Machines.no_room?(text)
      assert Repo.aggregate(Environment, :count) == 0
      refute_received {:smolvm, ["smolvm", "machine", "create" | _], _}

      Application.put_env(:koba, :machine_free, %{memory_free: 60_000, disk_free: 10_300})

      assert {:error, "Koba waits for free disk: the computer has 10300 MiB" <> _} =
               Machines.create("example/repo", "118")

      # The reserves are settings. A computer that gives no number counts as free.
      assert {:ok, %{memory_reserve: 1000, disk_reserve: 0}} =
               Actions.run("environment_settings", %{
                 "memory_reserve" => 1000,
                 "disk_reserve" => 0
               })

      assert {:ok, row} = Machines.create("example/repo", "118")
      assert :ok = Machines.remove(row.slot)
      Application.put_env(:koba, :machine_free, %{memory_free: nil, disk_free: nil})
      assert :ok = Machines.room(999_999)

      # A step waits, and the page Computers and the ticket say for what. Then the room is there.
      Work.save_setting(checks_place: "machine")
      Application.put_env(:koba, :machine_wait, 1)
      {:ok, looks} = Agent.start_link(fn -> 0 end)
      run = run!(clone)

      Application.put_env(:koba, :machine_free, fn ->
        case Agent.get_and_update(looks, &{&1, &1 + 1}) do
          0 ->
            %{memory_free: 100, disk_free: 90_000}

          _ ->
            send(owner, {:waiting, Machines.waiting(), Work.get(run.id).message})
            %{memory_free: 90_000, disk_free: 90_000}
        end
      end)

      assert {:machine, %{recorded: [%{status: 0}]}} =
               TicketMachine.checks(run, attempt(), [{".", "true"}], %{})

      assert_received {:waiting, [%{repository: "example/repo", number: "118", message: message}],
                       message}

      assert message =~ "Koba waits for free memory: the computer has 100 MiB"
      assert Machines.waiting() == []
      assert [%{state: "sleeps"}] = Repo.all(Environment)
    end

    test "K118-AC24 a machine without work sleeps by itself, and a command wakes it" do
      assert Machines.settings().idle == 10
      assert {:ok, idle} = Machines.create("example/repo", "118")
      assert {:ok, busy} = Machines.create("example/repo", "119")
      assert {:ok, fresh} = Machines.create("example/repo", "120")
      long_ago = DateTime.add(DateTime.utc_now(), -11 * 60, :second)

      Repo.update_all(from(e in Environment, where: e.slot in ^[idle.slot, busy.slot]),
        set: [used_at: long_ago]
      )

      # A machine that works now stays awake, also when its command is long.
      Repo.update_all(from(e in Environment, where: e.slot == ^busy.slot), set: [state: "works"])
      flush()

      assert Machines.sleep_idle() == 1
      name = Machines.machine(idle)
      assert_received {:smolvm, ["smolvm", "machine", "pause", "--name", ^name], _}
      refute_received {:smolvm, ["smolvm", "machine", "pause" | _], _}
      assert row(idle.slot).state == "sleeps"
      assert row(busy.slot).state == "works"
      assert row(fresh.slot).state == "ready"
      assert Machines.sleep_idle() == 0

      # The next command wakes it with a resume, so the programs of the guest go on.
      assert {:ok, _, 0} = Machines.command(idle.slot, ["true"])
      assert_received {:smolvm, ["smolvm", "machine", "resume", "--name", ^name], _}
      assert row(idle.slot).state == "ready"

      # 0 minutes is never.
      assert {:ok, %{idle: 0}} = Actions.run("environment_settings", %{"idle" => 0})

      Repo.update_all(from(e in Environment, where: e.slot == ^idle.slot),
        set: [used_at: long_ago]
      )

      assert Machines.sleep_idle() == 0
    end
  end
end
