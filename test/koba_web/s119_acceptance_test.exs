defmodule KobaWeb.S119AcceptanceTest do
  @moduledoc "Independent acceptance checks for #121, #123, #124, #138 and #147. See evidence/gh119/acceptance.md."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{Computers, Work}
  alias Koba.Computers.{Connections, Inventory}
  alias Koba.Workspaces.Registry

  @policy %{
    "allowed_actions" => ["read", "work"],
    "tracker_account" => nil,
    "instructions" => [],
    "model" => nil,
    "budget" => nil,
    "rex_target" => "local"
  }

  defp ticket do
    %{
      repository: "example/repo",
      number: 41,
      title: "Check the result",
      url: "https://example.test/41",
      work: [],
      parts: [],
      step: %{number: 3}
    }
  end

  # One workspace for each binding. Each one has the same repository.
  defp register!(root, bindings, policy \\ @policy) do
    path = Registry.path(root)
    File.mkdir_p!(Path.dirname(path))
    File.chmod!(Path.dirname(path), 0o700)
    entries = [%{"repository" => "example/repo", "path" => "repo"}]
    config = %{"schema_version" => 1, "repositories" => entries}

    {registry, ids} =
      Enum.reduce(bindings, {Registry.empty(), []}, fn binding, {registry, ids} ->
        {:ok, registry, id} = Registry.import_legacy(registry, config, binding)
        policy = %{policy | "rex_target" => binding["node"]}
        {:ok, registry, _} = Registry.configure(registry, id, [binding], entries, policy)
        {registry, ids ++ [id]}
      end)

    :ok = Registry.save(path, registry)
    {path, ids}
  end

  defp binding(node, path), do: %{"node" => node, "name" => "main", "path" => path}

  defp rex_log(root) do
    case File.read(Path.join(root, "rex.log")) do
      {:ok, text} -> text
      {:error, :enoent} -> ""
    end
  end

  describe "#121" do
    setup do
      root = agents!()
      %{root: root, workspace: Path.join(root, "workspace")}
    end

    test "K57-AC2 a connected computer of the inventory is not a target of a dispatch", c do
      {:ok, code} = Computers.new_code("node-b", DateTime.utc_now())
      code = code.text |> String.replace("-", "") |> Computers.hash()
      {:ok, id} = Computers.add(code, Computers.hash("node-b"), DateTime.utc_now())

      clone = %{
        "folder" => "work/repo",
        "repository" => "example/repo",
        "branch" => "main",
        "changes" => 0,
        "last_commit_at" => "none",
        "worktrees" => [],
        "worktrees_outside" => 0
      }

      # #127: a computer with another version than this Koba is `:incompatible`.
      state = %{version: to_string(Application.spec(:koba, :vsn)), rex: "works", clones: [clone]}
      :ok = Computers.save_state(id, state, DateTime.utc_now())
      start_supervised!(Connections)
      :ok = Connections.enter(id)

      # The best state that a row can have.
      assert [%{status: :inventory_only}] =
               Enum.filter(Inventory.rows(Computers.list(), [id]), &(&1.computer_id == id))

      register!(c.workspace, [binding("local", c.workspace)])

      for server <- ["node-b", id] do
        assert {:error, _} = Work.start(ticket(), %{"place" => "rex", "server" => server})
      end

      # A folder in Agents is not a registered root.
      :ok = Work.save_setting(place: "rex", server: "", folders: %{"node-b" => "/synthetic"})
      assert {:error, reason} = Work.start(ticket(), %{"place" => "rex", "server" => "node-b"})
      assert reason =~ "is different"

      assert Work.runs("example/repo", 41) == []
      refute rex_log(c.root) =~ "new "
    end

    test "K76-AC4 Koba checks the policy again between the start and the dispatch", c do
      register!(c.workspace, [binding("local", c.workspace)])
      :ok = :sys.suspend(Work.Server)
      start = Task.async(fn -> Work.start(ticket(), %{"place" => "rex"}) end)

      try do
        wait_until(fn -> Work.runs("example/repo", 41) != [] end)

        register!(c.workspace, [binding("local", c.workspace)], %{
          @policy
          | "allowed_actions" => ["read"]
        })
      after
        :sys.resume(Work.Server)
      end

      assert {:ok, run} = Task.await(start, 15_000)
      wait_until(fn -> Work.get(run.id).state == "failed" end)
      assert Work.get(run.id).message =~ "is different"
      refute rex_log(c.root) =~ "new "
    end
  end

  describe "#123" do
    setup do
      root = Path.join(System.tmp_dir!(), "s119-accept-#{System.unique_integer([:positive])}")
      File.mkdir_p!(root)
      before = Application.fetch_env!(:koba, :workspace)
      Application.put_env(:koba, :workspace, root)

      on_exit(fn ->
        Application.put_env(:koba, :workspace, before)
        File.rm_rf!(root)
      end)

      %{workspace: root}
    end

    test "K58-AC2 the same preview two times gives one result and no write", c do
      {path, _} = register!(c.workspace, [binding("local", c.workspace)])
      before = File.read!(path)
      {:ok, view, _} = live(%{c.conn | host: "localhost"}, ~p"/repositories")

      [first, second] =
        for name <- ["example/new", " example/new "] do
          view |> form("#preview-form", preview: %{repository: name}) |> render_submit()
          view |> element("#preview-json") |> render()
        end

      assert first == second
      assert File.read!(path) == before
    end

    test "K58-AC3 a save for another workspace changes nothing", c do
      {path, [own, other]} =
        register!(c.workspace, [binding("local", c.workspace), binding("node-b", "/synthetic")])

      before = File.read!(path)
      {:ok, registry} = Registry.load(path)
      {:ok, view, _} = live(%{c.conn | host: "localhost"}, ~p"/repositories")

      {:ok, %{version: own_version}} = Registry.pin(registry, own)
      {:ok, %{version: other_version}} = Registry.pin(registry, other)

      # The other workspace, a mixed pair, and a workspace that does not exist.
      for {id, version} <- [
            {other, other_version},
            {other, own_version},
            {own, other_version},
            {"ws-missing", own_version}
          ] do
        render_hook(view, "workspace-repository", %{
          "workspace_repository" => %{
            "id" => id,
            "version" => version,
            "root" => "main",
            "repository" => "example/new"
          }
        })

        assert has_element?(view, "#flash-error", "The registry was not changed")
        assert File.read!(path) == before
      end
    end
  end

  describe "#124" do
    @release "1.0.0-abcdef0"

    setup do
      folder = Path.join(System.tmp_dir!(), "s119-local-#{System.unique_integer([:positive])}")
      program = Path.join(folder, "versions/#{@release}/bin/koba")
      File.mkdir_p!(Path.dirname(program))
      File.chmod!(folder, 0o700)
      on_exit(fn -> File.rm_rf!(folder) end)
      File.write!(program, "#!/bin/sh\ncat \"$(dirname \"$0\")/look\"\n")
      File.chmod!(program, 0o755)
      File.write!(Path.join(folder, "current"), @release <> "\n")
      File.write!(Path.join(folder, "koba.pid"), "#{System.pid()}\n")
      %{folder: folder, look: Path.join(Path.dirname(program), "look")}
    end

    # A false Koba. It gives its version, or it accepts a connection and says nothing.
    defp serve!(folder, kind) do
      {:ok, socket} =
        :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

      {:ok, port} = :inet.port(socket)
      start_supervised!({Task, fn -> accept(socket, kind) end})
      settings = Path.join(folder, "settings")
      File.write!(settings, "PORT=#{port}\nSECRET_KEY_BASE=synthetic\n")
      File.chmod!(settings, 0o600)
    end

    defp accept(socket, kind) do
      {:ok, client} = :gen_tcp.accept(socket)
      {:ok, _} = :gen_tcp.recv(client, 0)

      if kind == :answers do
        body = ~s(<footer id="koba-version">Koba #{@release}</footer>)

        :gen_tcp.send(client, [
          "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: #{byte_size(body)}\r\n\r\n",
          body
        ])

        :gen_tcp.close(client)
      end

      accept(socket, kind)
    end

    defp check(folder) do
      System.cmd("perl", ["scripts/local.pl", "check"],
        env: [{"KOBA_LOCAL", folder}, {"OSHABERI_API_TOKEN", ""}],
        stderr_to_stdout: true
      )
    end

    defp look!(c, fields), do: File.write!(c.look, "KOBA-LOOK #{Jason.encode!(fields)}\n")

    test "K56-AC1 K56-AC3 an old version never gives zero for a count that it omits", c do
      serve!(c.folder, :answers)
      full = %{new: [], unknown: [], work: [], flow: 2, rex: 3}

      look!(c, full)
      assert {text, 0} = check(c.folder)
      assert text =~ "Open runs in Rex: 3"

      for look <- [Map.delete(full, :rex), %{full | rex: nil}] do
        look!(c, look)
        assert {text, 0} = check(c.folder)
        assert text =~ "Open runs in Rex: unknown"
        assert text =~ "Durable headless runs: 2"
      end

      for look <- [Map.delete(full, :flow), %{full | flow: nil}, Map.delete(full, :work), %{}] do
        look!(c, look)
        assert {text, 1} = check(c.folder)
        assert text =~ "cannot report the restart risk"
        refute text =~ ~r/runs(?: in Rex)?: 0/
      end

      # The program of the release ends without a word.
      File.write!(c.look, "")
      assert {text, 1} = check(c.folder)
      assert text =~ "cannot report the restart risk"
    end

    test "K56-AC3 a release that accepts a connection and says nothing is not ready", c do
      serve!(c.folder, :silent)
      look!(c, %{new: [], unknown: [], work: [], flow: 0, rex: 0})
      assert {text, 1} = check(c.folder)
      assert text =~ "does not answer"
      refute text =~ ~r/runs(?: in Rex)?: 0/
    end
  end

  describe "#138" do
    test "K63-AC1 each proxy header closes the tool, and server mode wins over the opt-in" do
      local = %{Phoenix.ConnTest.build_conn(:post, "/tidewave/mcp") | host: "localhost"}
      assert KobaWeb.Access.dev_tools?(local, :dev, true, false)
      refute KobaWeb.Access.dev_tools?(local, :dev, true, true)

      for name <- ~w(x-forwarded-for x-forwarded-host x-forwarded-proto x-real-ip forwarded
                     tailscale-user-login) do
        proxied = put_req_header(local, name, "127.0.0.1")
        refute KobaWeb.Access.dev_tools?(proxied, :dev, true, false), name
      end

      refute KobaWeb.Access.dev_tools?(
               %{local | host: "localhost.example.test"},
               :dev,
               true,
               false
             )
    end
  end

  describe "#147" do
    test "K67-AC1 K67-AC2 the guide fits 32768 bytes and the reference keeps its sections" do
      assert File.stat!("AGENTS.md").size < 32_768
      reference = File.read!("docs/phoenix-usage.md")

      for section <- ~w(elixir phoenix ecto html liveview) do
        [_, rest] = String.split(reference, "<!-- phoenix:#{section}-start -->")
        [text, _] = String.split(rest, "<!-- phoenix:#{section}-end -->")
        assert text =~ ~r/^\s*- /m, section
      end
    end
  end
end
