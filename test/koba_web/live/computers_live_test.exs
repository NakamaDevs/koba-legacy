defmodule KobaWeb.ComputersLiveTest do
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ConnectorFixture
  import Phoenix.LiveViewTest

  alias Koba.{Computers, Connector, Repo}
  alias Koba.Computers.{Connections, Message}

  setup {Koba.FolderFixture, :folder}

  setup %{conn: conn} do
    %{conn: %{conn | host: "localhost"}, port: koba!()}
  end

  # A computer without a connection.
  defp saved!(name, clones) do
    {:ok, code} = Computers.new_code(name, DateTime.utc_now())
    code = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, id} = Computers.add(code, Computers.hash(name), DateTime.utc_now())
    state = %{version: "0.26.0", rex: "off", clones: clones}
    :ok = Computers.save_state(id, state, ~U[2026-12-27 14:05:00.000000Z])
    id
  end

  defp clone(fields) do
    Map.merge(
      %{
        "folder" => "work/app",
        "repository" => "example/app",
        "branch" => "main",
        "changes" => 0,
        "last_commit_at" => "none",
        "worktrees" => [],
        "worktrees_outside" => 0
      },
      fields
    )
  end

  test "K57-AC1 K57-AC2 K57-AC3 compare and filter clones without starting a step", %{conn: conn} do
    first = saved!("One", [clone(%{}), clone(%{"folder" => "lab/app"})])
    second = saved!("Two", [clone(%{})])
    {:ok, view, _} = live(conn, ~p"/computers")
    assert has_element?(view, "#target-inventory [data-node='#{first}']", "3 copies")
    assert has_element?(view, "#target-inventory [data-node='#{second}']", "Offline")
    refute has_element?(view, "#target-rows button")

    view |> form("#target-filter", target: %{root: "lab", q: "APP"}) |> render_change()
    assert has_element?(view, "#target-rows [data-node='#{first}']", "lab/app")
    refute has_element?(view, "#target-rows [data-node='#{second}']")
    view |> form("#target-filter", target: %{q: "no-match"}) |> render_change()
    assert has_element?(view, "#targets-empty")
    view |> element("#targets-reset") |> render_click()
    assert has_element?(view, "#target-rows [data-node='#{second}']")
    assert :ok = Connections.enter(second)
    wait(fn -> has_element?(view, "#target-rows [data-node='#{second}']", "Old inventory") end)
    refute_received {:ask, _, _}
  end

  test "K34-AC1 K34-AC2 K34-AC4 add, look, read again, and remove", context do
    {:ok, view, _html} = live(context.conn, ~p"/computers")
    assert has_element?(view, "header nav a", "Computers")
    assert has_element?(view, "#this-computer a[href='/repositories']")
    assert has_element?(view, "#this-computer a[href='/agents']")
    refute has_element?(view, "#add-computer-dialog")

    view |> element("#add-computer") |> render_click()
    view |> form("#add-computer-form", computer: %{name: " "}) |> render_submit()
    assert has_element?(view, "#add-computer-form [role=alert]", "1 to 40 characters")
    view |> form("#add-computer-form", computer: %{name: "one"}) |> render_submit()

    [code] =
      Regex.run(~r/[A-Z2-7]{4}(?:-[A-Z2-7]{4}){3}/, view |> element("#computer-code") |> render())

    # Another page, and a new load, do not have it.
    {:ok, _other, html} = live(context.conn, ~p"/computers")
    refute html =~ code

    one = computer!(context.tmp_dir, "one", context.port)
    Koba.GitFixture.git!(one.clone, ["worktree", "add", "-q", "-b", "feat/x", ".worktrees/x"])
    assert Connector.add(code, options(one)) == :ok
    wait(fn -> not has_element?(view, "#add-computer-dialog") end)
    id = Computers.by_key(key(one))
    assert has_element?(view, "#computer-#{id}", "Not connected yet")

    connect!(one, id)
    two = computer!(context.tmp_dir, "two", context.port, 1)
    second = add!(two)
    connect!(two, second)
    wait(fn -> has_element?(view, "#computer-#{second}", "Rex server does not run") end)
    assert has_element?(view, "#computer-#{id} [data-connected=true]", "Connected")
    assert has_element?(view, "#computer-#{id}", "1 clone, 1 worktree")
    assert has_element?(view, "#computer-#{id}", "Rex server works")
    assert has_element?(view, "#computer-#{second}", "1 clone, 0 worktrees")

    {:ok, page, _html} = live(context.conn, ~p"/computers/#{id}")
    assert has_element?(page, "[data-clone='work/one']", "Example/one")
    assert has_element?(page, "[data-worktree='work/one/.worktrees/x']", "feat/x")
    refute has_element?(page, "[data-clone='work/two']")

    File.write!(Path.join(one.clone, ".worktrees/x/new.txt"), "x")
    page |> element("#read-again") |> render_click()

    wait(fn ->
      has_element?(page, "[data-worktree='work/one/.worktrees/x']", "1 changed file")
    end)

    File.write!(Path.join(one.clone, ".worktrees/x/newer.txt"), "x")
    page |> element("[data-clone='work/one'] button") |> render_click()

    wait(fn ->
      has_element?(page, "[data-worktree='work/one/.worktrees/x']", "2 changed files")
    end)

    # The button of the dialog, after the first one opened it.
    assert has_element?(page, "#remove-computer", "The clones and")
    page |> element("#remove-yes") |> render_click()
    assert_redirect(page, ~p"/computers")
    wait(fn -> not has_element?(view, "#computer-#{id}") end)
    assert has_element?(view, "#computer-#{second} [data-connected=true]")
    assert File.dir?(one.clone)
  end

  test "K34-AC10 an error in the page does not write the code to the log", %{conn: conn} do
    Process.flag(:trap_exit, true)
    {:ok, view, _html} = live(conn, ~p"/computers")
    view |> element("#add-computer") |> render_click()
    view |> form("#add-computer-form", computer: %{name: "one"}) |> render_submit()
    html = view |> element("#computer-code") |> render()
    [code] = Regex.run(~r/[A-Z2-7]{4}(?:-[A-Z2-7]{4}){3}/, html)

    log = capture_log(fn -> catch_exit(render_click(view, "unknown", %{})) end)
    assert log =~ "no function clause"
    # The log has the assigns, without the code.
    assert log =~ "Koba.Computers.NewCode"
    refute log =~ code
    refute log =~ String.replace(code, "-", "")
  end

  test "an old error is not in a new dialog", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/computers")
    view |> element("#add-computer") |> render_click()
    view |> form("#add-computer-form", computer: %{name: " "}) |> render_submit()
    assert has_element?(view, "#add-computer-form [role=alert]")
    render_click(view, "close", %{})
    view |> element("#add-computer") |> render_click()
    assert has_element?(view, "#add-computer-form")
    refute has_element?(view, "#add-computer-form [role=alert]")
  end

  test "the page does not say no changes when nobody knows it", %{conn: conn} do
    broken =
      clone(%{
        "folder" => "work/broken",
        "branch" => nil,
        "changes" => nil,
        "last_commit_at" => nil,
        "worktrees_outside" => nil
      })

    log = clone(%{"folder" => "work/log", "last_commit_at" => nil})
    id = saved!("one", [clone(%{}), broken, log])
    {:ok, view, _html} = live(conn, ~p"/computers")
    assert has_element?(view, "#computer-#{id}", "Not all is known about 2 clones")

    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")
    assert has_element?(page, "[data-clone='work/app']", "no changes")
    assert has_element?(page, "[data-clone='work/app']", "commit: none")
    refute has_element?(page, "[data-clone='work/app']", "not known")
    assert has_element?(page, "[data-clone='work/log']", "no changes")
    assert has_element?(page, "[data-clone='work/log']", "commit: not known")

    for text <-
          ["branch not known", "changes not known", "commit: not known", "Worktrees not"] ++
            [
              "gave no answer",
              "cannot read",
              "cannot send the name",
              "more than 2,000",
              "has a link"
            ],
        # Each cause that the computer can have.
        do: assert(has_element?(page, "[data-clone='work/broken']", text))

    refute has_element?(page, "[data-clone='work/broken']", "no changes")
    Computers.broadcast({:computer_refused, id, "read_failed"})
    assert render(page) =~ "could not read its folders"
  end

  test "K34-AC5 the page has the time and the last state without a connection", %{conn: conn} do
    id = saved!("away", [clone(%{"worktrees_outside" => 2})])
    time = Koba.Tasks.clock(~U[2026-12-27 14:05:00Z])

    {:ok, view, _html} = live(conn, ~p"/computers")

    assert has_element?(
             view,
             "#computer-#{id} [data-connected=false]",
             "Not connected since #{time}"
           )

    assert has_element?(view, "#computer-#{id}", "1 clone")

    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")
    assert has_element?(page, "[data-connected=false]", "Not connected since #{time}")
    assert has_element?(page, "[data-clone='work/app']", "2 worktrees outside")
    assert has_element?(page, "#read-again[disabled]")
    render_click(page, "read", %{})
    assert has_element?(page, "#flash-error", "not connected")

    Computers.broadcast({:computer_refused, id, "file_error"})
    assert render(page) =~ "connector.json has an error"
  end

  test "a branch that no message can have is not the same as no branch", %{conn: conn} do
    id = saved!("one", [clone(%{"branch" => nil})])
    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")
    assert has_element?(page, "[data-clone='work/app']", "no known branch")
  end

  test "K34-AC14 HTML of a computer is plain text", %{conn: conn} do
    html = "<script>alert(1)</script>"
    id = saved!("<i>x</i>", [clone(%{"branch" => html, "folder" => "work/<b>app<b>"})])

    for path <- [~p"/computers", ~p"/computers/#{id}"] do
      {:ok, _view, text} = live(conn, path)
      refute text =~ "<script>alert"
      refute text =~ "<i>x"
      refute text =~ "<b>app"
    end

    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")
    assert has_element?(page, "[data-clone]", html)
  end

  defp worktrees(folders, time) do
    for folder <- folders,
        do: %{"folder" => folder, "branch" => "", "changes" => 0, "last_commit_at" => time}
  end

  test "K34-AC14 both pages show the lowest and the highest value of each field", %{conn: conn} do
    long = String.duplicate("a", 100)
    name = &String.pad_trailing(&1, 1_000, "a")
    first = "1970-01-01T00:00:00Z"
    last = "9999-12-31T23:59:59Z"

    low = %{
      "folder" => "a",
      "repository" => "a/b",
      "branch" => "",
      "last_commit_at" => first,
      "worktrees" => worktrees(["b"], first)
    }

    high = %{
      "folder" => name.("work/high"),
      "repository" => long <> "/" <> long,
      "branch" => String.duplicate("ü", 500),
      "changes" => 10_000_000,
      "last_commit_at" => last,
      "worktrees" => worktrees([name.("work/")], last),
      "worktrees_outside" => 10_000_000
    }

    empty = Map.new(clone(%{}), fn {field, _} -> {field, nil} end)
    empty = %{empty | "folder" => "work/empty", "worktrees" => []}
    most = for n <- 1..1_997, do: clone(%{"folder" => "c/#{n}"})
    full = clone(%{"worktrees" => worktrees(Enum.map(1..2_000, &"w/#{&1}"), nil)})

    for {version, rex, clones} <- [
          {"0", "off", []},
          {String.duplicate("9", 40), "works", [clone(low), clone(high), empty | most]},
          {"1", "not_installed", [full]}
        ] do
      fields = %{"id" => nil, "version" => version, "rex" => rex, "clones" => clones}
      assert {:ok, {:state, nil, state}} = Message.from_computer("state", fields)
      id = saved!("computer #{rex}", [])
      :ok = Computers.save_state(id, state, DateTime.utc_now())

      {:ok, view, _html} = live(conn, ~p"/computers")
      assert has_element?(view, "#computer-#{id}", "#{length(clones)} clone")
      {:ok, page, _html} = live(conn, ~p"/computers/#{id}")
      assert has_element?(page, "#clones", "Clones (#{length(clones)})")
      assert has_element?(page, "#remove-yes")

      if rex == "works" do
        for %{"last_commit_at" => time} = clone <- [low, high],
            {kind, folder} <- [
              {"clone", clone["folder"]},
              {"worktree", hd(clone["worktrees"])["folder"]}
            ] do
          {:ok, time, 0} = DateTime.from_iso8601(time)
          assert has_element?(page, "[data-#{kind}='#{folder}']", Koba.Tasks.clock(time))
        end
      end
    end
  end

  test "K34-AC14 an old row with a wrong time stops no page and no removal", %{conn: conn} do
    times = ["1900-01-01T00:00:00Z", "9999-12-31T23:59:59-14:00", "yesterday", "", 1]

    clones =
      for {time, n} <- Enum.with_index(times) do
        worktrees = worktrees(["w/#{n}"], time)
        clone(%{"folder" => "c/#{n}", "last_commit_at" => time, "worktrees" => worktrees})
      end

    # The database can have such a row from a version without the limits.
    id = saved!("old", clones)
    {:ok, view, _html} = live(conn, ~p"/computers")
    assert has_element?(view, "#computer-#{id}", "5 clones")

    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")

    for n <- 0..4,
        item <- ["[data-clone='c/#{n}'] > div", "[data-worktree='w/#{n}']"],
        do: assert(has_element?(page, item, "commit: not known"))

    page |> element("#remove-yes") |> render_click()
    assert_redirect(page, ~p"/computers")
    refute Computers.get(id)
  end

  test "K34-AC16 a visitor who cannot start an agent changes nothing", %{conn: conn, port: port} do
    id = saved!("one", [clone(%{})])
    # This process is the connection of the computer, so each message would come here.
    :ok = Connections.enter(id)
    # Another device of the tailnet has no name of a person.
    conn = %{conn | host: "koba.example.ts.net"}
    conn = put_req_header(conn, "x-forwarded-for", "192.0.2.1")
    assert port > 0

    {:ok, view, _html} = live(conn, ~p"/computers")
    refute has_element?(view, "#add-computer")

    for {event, fields} <- [{"open", %{}}, {"add", %{"computer" => %{"name" => "x"}}}],
        do: assert(render_click(view, event, fields) =~ "Koba does not know you")

    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")
    refute has_element?(page, "#read-again")
    refute has_element?(page, "#remove-computer")
    refute has_element?(page, "[data-clone] button")

    for {event, fields} <- [
          {"read", %{}},
          {"read-folder", %{"folder" => "work/app"}},
          {"remove", %{}}
        ],
        do: assert(render_click(page, event, fields) =~ "Koba does not know you")

    refute_received {:ask, _, _}
    assert Repo.aggregate(Computers.Code, :count) == 0
    assert Computers.get(id)
  end

  test "an event with an unknown name does not stop the page", %{conn: conn} do
    id = saved!("studio", [clone(%{})])
    {:ok, page, _html} = live(conn, ~p"/computers/#{id}")

    render_hook(page, "not-an-event", %{})
    assert has_element?(page, "[data-clone='work/app']")
  end

  describe "the environments of this computer (#118)" do
    setup do
      owner = self()
      {:ok, machines} = Agent.start_link(fn -> %{"koba-repo-7-9" => true} end)

      # A false Tart. No test starts a machine.
      runner = fn words, _options ->
        send(owner, {:tart, words})

        case words do
          ["tart", "clone", _image, name] -> Agent.update(machines, &Map.put(&1, name, false))
          ["perl" | rest] -> Agent.update(machines, &Map.put(&1, List.last(rest), true))
          ["tart", "stop", name] -> Agent.update(machines, &Map.replace(&1, name, false))
          ["tart", "delete", name] -> Agent.update(machines, &Map.delete(&1, name))
          _ -> :ok
        end

        case words do
          ["tart", "list" | _] ->
            rows =
              for {name, running} <- Agent.get(machines, & &1),
                  do: %{"Name" => name, "Running" => running, "Size" => 2}

            {Jason.encode!(rows), 0}

          _ ->
            {"", 0}
        end
      end

      Koba.ApiFixture.home!()
      Application.put_env(:koba, :tart_installed, true)
      Application.put_env(:koba, :tart_runner, runner)
      Application.put_env(:koba, :work_databases, [])

      on_exit(fn ->
        Application.put_env(:koba, :tart_installed, false)
        Application.delete_env(:koba, :tart_runner)
        Application.delete_env(:koba, :work_databases)
      end)

      :ok
    end

    test "K118-AC11 the page lists them, and creates, sleeps, wakes and removes a machine", %{
      conn: conn
    } do
      folder = Path.join([Koba.Work.home(), ".koba", "tmp", "repo_145_5"])
      File.mkdir_p!(folder)

      Repo.insert!(%Koba.Work.Environment{
        slot: 1,
        worktree: "|/work/repo-7",
        repository: "example/repo",
        number: "7",
        name: "repo_7_1",
        database: "koba_repo_7_1",
        port: 21_010,
        ports: 10,
        added_at: DateTime.utc_now()
      })

      {:ok, view, _html} = live(conn, ~p"/computers")
      assert has_element?(view, "#machine-engine", "tart")
      assert has_element?(view, "#machine-engines", "tart")
      assert has_element?(view, "#environment-1[data-state=worktree]", "example/repo#7")
      refute has_element?(view, "#environment-1 button")
      assert has_element?(view, "#leftover-repo_145_5", "a temporary folder")
      assert has_element?(view, "#leftover-koba-repo-7-9", "a machine")

      view
      |> form("#environment-form", %{repository: "example/repo", number: "118"})
      |> render_submit()

      assert render_async(view) =~ "koba-repo-118-2"
      assert has_element?(view, "#environment-2[data-state=ready]", "RAM limit 2048 MiB")
      assert_received {:tart, ["tart", "clone", _, "koba-repo-118-2"]}

      view |> element("#environment-sleep-2") |> render_click()
      render_async(view)
      assert has_element?(view, "#environment-2[data-state=sleeps]")
      view |> element("#environment-wake-2") |> render_click()
      render_async(view)
      assert has_element?(view, "#environment-2[data-state=ready]")
      view |> element("#environment-remove-2") |> render_click()
      render_async(view)
      refute has_element?(view, "#environment-2")
      assert_received {:tart, ["tart", "delete", "koba-repo-118-2"]}

      view |> element("#leftover-remove-repo_145_5") |> render_click()
      render_async(view)
      refute File.exists?(folder)
      view |> element("#leftover-remove-koba-repo-7-9") |> render_click()
      render_async(view)
      refute has_element?(view, "#leftovers")
      assert has_element?(view, "#environment-1")
    end

    test "K118-AC25 the page shows the tickets that wait, the images, and the settings", %{
      conn: conn
    } do
      now = DateTime.utc_now(:second)

      Repo.insert!(%Koba.Work.Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "118",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".",
        branch: "main",
        state: "working",
        message:
          "Koba waits for free memory: the computer has 100 MiB, and a new machine needs more.",
        started_at: now,
        changed_at: now
      })

      root = Koba.Sandbox.Images.root()
      File.mkdir_p!(root)

      File.write!(
        Path.join(root, "example-repo-abc.smolmachine"),
        String.duplicate("i", 1_048_576)
      )

      File.write!(
        Path.join(root, "example-repo-abc.json"),
        Jason.encode!(%{
          name: "example-repo-abc",
          repository: "example/repo",
          key: "abc",
          machine_bytes: 3_145_728,
          seconds: 104,
          built_at: "2026-12-30T10:00:00Z"
        })
      )

      {:ok, view, _html} = live(conn, ~p"/computers")
      assert has_element?(view, "#environment-waits-118", "Koba waits for free memory")
      assert has_element?(view, "#image-example-repo-abc", "file 1.0 MiB")
      assert has_element?(view, "#image-example-repo-abc", "a new machine 3.0 MiB")
      assert has_element?(view, "#machines-checks option[selected][value=host]")

      view
      |> form("#machines-form", %{
        checks: "machine",
        memory_reserve: 2000,
        disk_reserve: 5000,
        idle: 3
      })
      |> render_submit()

      render_async(view)

      assert Koba.Sandbox.Machines.settings() ==
               %{checks: "machine", memory_reserve: 2000, disk_reserve: 5000, idle: 3}

      assert has_element?(view, "#machines-checks option[selected][value=machine]")

      view |> element("#image-remove-example-repo-abc") |> render_click()
      render_async(view)
      assert has_element?(view, "#images-empty")
      refute File.exists?(Path.join(root, "example-repo-abc.smolmachine"))
    end

    test "K118-AC12 without the engine, the page says so and has no button to create", %{
      conn: conn
    } do
      Application.put_env(:koba, :tart_installed, false)
      {:ok, view, _html} = live(conn, ~p"/computers")
      assert has_element?(view, "#no-machine-engine", "No virtual machine engine is installed")
      refute has_element?(view, "#environment-form")
      assert render_hook(view, "environment-create", %{"repository" => "a/b", "number" => "1"})
      assert render_async(view) =~ "No virtual machine engine is installed"
      refute_received {:tart, ["tart", "clone" | _]}
    end
  end

  test "an unknown computer goes back to the list", %{conn: conn} do
    for id <- [Ecto.UUID.generate(), "x"],
        do:
          assert({:error, {:live_redirect, %{to: "/computers"}}} = live(conn, "/computers/#{id}"))
  end
end
