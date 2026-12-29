defmodule KobaWeb.NoticesLiveTest do
  @moduledoc "The panel, the page, and the setting. See `docs/specs/k49-notifications-and-discord.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture, only: [run!: 3, ask!: 1]
  import Phoenix.LiveViewTest

  alias Koba.{Notices, Repo, Workspace}
  alias Koba.Notices.{Discord, Message, Notice}

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    config!(%{"threads" => %{"repo" => "67890"}})
    %{conn: %{conn | host: "localhost"}}
  end

  defp config!(discord) do
    discord = Map.merge(%{"url" => "https://oshaberi.example.com", "guild" => "12345"}, discord)

    {:ok, config} =
      Koba.Config.normalize(%{
        "schema_version" => 1,
        "discord" => discord,
        "repositories" => [
          %{"repository" => "example/repo"},
          %{"repository" => "example/other"}
        ]
      })

    path = Path.join(System.tmp_dir!(), "koba-#{System.unique_integer([:positive])}.json")
    File.write!(path, Koba.Config.encode(config))
    :ok = Workspace.read_config(path)
    File.rm!(path)
  end

  defp stopped!(number) do
    run = run!(number, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run)
    :ok = Koba.Work.Notice.stopped(run, :question)
    Repo.get_by!(Notice, run_id: run.id)
  end

  # A run on the false Rex, with its app on this computer.
  defp on_rex!(state) do
    root = Koba.AgentFixture.agents!()
    Koba.AgentFixture.app!(root)
    fields = [mode: "steps", state: state, place: "rex", session: "session:1", block: "block:t2"]
    tabs = for n <- 1..2, do: {n, "claude", "done", [window: "w#{n}", block: "block:t#{n}"]}
    run = run!(7, fields, tabs)
    :ok = Koba.Work.Notice.stopped(run, :failed)
    {root, Repo.get_by!(Notice, run_id: run.id)}
  end

  # A person of another computer on the private network, without a name.
  defp stranger(conn),
    do: %{conn | host: "koba.example.ts.net", remote_ip: {192, 0, 2, 7}}

  test "K49-AC4 the button has the number, and the panel shows and closes", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/repositories")
    refute has_element?(view, "#notices-count")

    # A page that is open gets the new number at once.
    notice = stopped!(7)
    assert has_element?(view, "#notices-count", "1")
    assert has_element?(view, "#notices-button[aria-label='Notifications: 1 open']")

    view |> element("#notices-button") |> render_click()
    row = "#panel-notice-#{notice.id}"
    assert has_element?(view, "#{row} a[href='/tickets/example/repo/7']", "needs your answer")
    assert Repo.reload(notice).state == "seen"

    view |> element("#panel-done-#{notice.id}") |> render_click()
    refute has_element?(view, row)
    refute has_element?(view, "#notices-count")
    assert has_element?(view, "#notices-panel", "Nothing waits for you.")

    render_hook(view, "notices-close", %{})
    refute has_element?(view, "#notices-panel")
    assert_push_event(view, "focus-on", %{id: "notices-button"})
  end

  test "K49-AC4 the page has the open ones and the done ones", %{conn: conn} do
    first = stopped!(7)
    second = stopped!(8)
    Notices.finish(first.id)

    {:ok, view, _html} = live(conn, ~p"/notifications")
    assert has_element?(view, "#page-notice-#{second.id}")
    refute has_element?(view, "#page-notice-#{first.id}")

    view |> element("nav[aria-label=State] a", "Done") |> render_click()
    assert has_element?(view, "#page-notice-#{first.id}[data-state=done]")
    refute has_element?(view, "#page-done-#{first.id}")

    view |> element("nav[aria-label=State] a", "Open") |> render_click()
    view |> element("#notices-done") |> render_click()
    assert Notices.open_count() == 0
    assert has_element?(view, "#notices", "Nothing waits for you.")
  end

  test "K49-AC5 a person who may not act changes nothing", %{conn: conn} do
    notice = stopped!(7)
    {:ok, view, _html} = live(stranger(conn), ~p"/notifications")
    refute has_element?(view, "#page-done-#{notice.id}")
    refute has_element?(view, "#notices-done")
    refute has_element?(view, "#discord button")

    view |> element("#notices-button") |> render_click()
    assert Repo.reload(notice).state == "new"

    for {name, values} <- [
          {"notice-done", %{"id" => to_string(notice.id)}},
          {"notices-done", %{}},
          {"discord", %{"repository" => "example/repo", "on" => "true"}},
          {"discord-again", %{"id" => "1"}}
        ] do
      render_hook(view, "lv:clear-flash", %{})
      render_hook(view, name, values)
      assert has_element?(view, "#flash-error", "Koba does not know you")
    end

    assert Repo.reload(notice).state == "new"
    refute Discord.on?("example/repo")
  end

  test "K49-AC7 the owner turns a repository on and off", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/notifications")
    row = "#discord-example-repo"

    assert has_element?(
             view,
             "#{row}[data-on=false]",
             "Private: the number, the kind, and the links"
           )

    assert has_element?(view, "#{row}", "Thread: repo")
    assert has_element?(view, "#no-page") or has_element?(view, "#discord-problem")
    # Without a thread and a feed, there is no place for the messages.
    assert has_element?(view, "#discord-others #discord-example-other button[disabled]")

    view |> element("#{row} button", "Turn on") |> render_click()
    assert has_element?(view, "#{row}[data-on=true]")
    assert Discord.on?("example/repo")

    view |> element("#{row} button", "Turn off") |> render_click()
    refute Discord.on?("example/repo")

    # A name that koba.json does not have changes nothing.
    render_hook(view, "discord", %{"repository" => "example/none", "on" => "true"})
    refute Discord.on?("example/none")
  end

  test "K49-AC12 the page shows the delivery and the reason of a failure", %{conn: conn} do
    Discord.turn("example/repo", true)
    notice = stopped!(7)
    now = DateTime.utc_now(:second)

    message =
      Repo.insert!(%Message{
        kind: "stop",
        thread: "67890",
        text: "a",
        key: "synthetic",
        state: "failed",
        unsure: true,
        error: "Oshaberi does not accept the token",
        next_at: now
      })

    notice |> Ecto.Changeset.change(message_id: message.id) |> Repo.update!()
    {:ok, view, _html} = live(conn, ~p"/notifications")
    assert has_element?(view, "[data-delivery=failed]", "Oshaberi does not accept the token.")
    view |> element("#again-#{message.id}") |> render_click()
    assert Repo.reload(message).state == "waiting"

    message |> Ecto.Changeset.change(state: "delivered", delivered_at: now) |> Repo.update!()
    Notices.broadcast()
    link = "https://discord.com/channels/12345/67890"
    assert has_element?(view, "[data-delivery=delivered] a[href='#{link}']")
  end

  test "K49-AC14 the link of a notification opens its ticket", %{conn: conn} do
    notice = stopped!(7)

    assert {:error, {:live_redirect, %{to: "/tickets/example/repo/7"}}} =
             live(conn, ~p"/notifications/#{notice.id}")

    assert Repo.reload(notice).state == "seen"

    for id <- ["0", "999999", "a", "99999999999999999999999"] do
      assert {:error, {:live_redirect, %{to: "/notifications"}}} =
               live(conn, "/notifications/" <> id)
    end
  end

  test "K49-AC15 the second link shows the newest tab in Rex, and then the ticket", %{conn: conn} do
    stop_supervised!(Koba.Work.Programs)
    {root, notice} = on_rex!("failed")
    {:ok, view, _html} = live(conn, ~p"/notifications/#{notice.id}/rex")
    assert {"/tickets/example/repo/7", flash} = assert_redirect(view, 10_000)
    assert flash["info"] =~ "Rex"
    log = File.read!(Path.join(root, "rex.log"))
    assert log =~ "block focus -s session:1 block:t2"
    assert log =~ "do session.select session_id=session:1"
  end

  test "K49-AC15 a stranger, and a preview without a connection, change nothing in Rex",
       context do
    stop_supervised!(Koba.Work.Programs)
    {root, notice} = on_rex!("failed")
    log = fn -> File.exists?(Path.join(root, "rex.log")) end
    assert context.conn |> get(~p"/notifications/#{notice.id}/rex") |> html_response(200)
    refute log.()
    assert Repo.reload(notice).state == "new"

    assert {:error, {:live_redirect, %{to: "/tickets/example/repo/7"}}} =
             live(stranger(context.conn), ~p"/notifications/#{notice.id}/rex")

    refute log.()
    assert Repo.reload(notice).state == "new"
  end
end
