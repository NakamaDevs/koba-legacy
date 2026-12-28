defmodule KobaWeb.ComputersLiveTest do
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ConnectorFixture
  import Phoenix.LiveViewTest

  alias Koba.{Computers, Connector, Repo}
  alias Koba.Computers.Connections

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
            ["gave no answer", "cannot read", "cannot send the name", "more than 2,000"],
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

  test "an unknown computer goes back to the list", %{conn: conn} do
    for id <- [Ecto.UUID.generate(), "x"],
        do:
          assert({:error, {:live_redirect, %{to: "/computers"}}} = live(conn, "/computers/#{id}"))
  end
end
