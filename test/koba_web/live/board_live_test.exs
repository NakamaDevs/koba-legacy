defmodule KobaWeb.BoardLiveTest do
  @moduledoc "The page of a board. See `docs/specs/k44-keep-the-board-current.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.BoardFixture, except: [accept!: 1, accept!: 2]
  import Phoenix.LiveViewTest

  alias Koba.{Repo, Upkeep}
  alias Koba.Upkeep.OwnRules

  @path "/boards/example/repo"
  @server ["component:server"]

  # Only the address of this computer has the access of K17.
  setup %{conn: conn} do
    server!()
    %{conn: %{conn | host: "localhost"}}
  end

  defp open!(conn) do
    {:ok, view, _html} = live(conn, @path)
    view
  end

  defp again(view) do
    settle!()
    send(view.pid, :refresh)
    render(view)
  end

  defp box(row), do: "#on-#{row.id}"
  defp select(row), do: ~s(select[name="rows[#{row.id}][value]"])

  test "the page Tasks has the board, and its page starts the preview", %{conn: conn} do
    github!([issue(1, labels: @server)])
    {:ok, tasks, _html} = live(conn, "/tasks")
    # On a phone, the table scrolls in its card, and the page keeps its width.
    assert has_element?(tasks, "#project-boards .overflow-x-auto #boards")
    assert has_element?(tasks, "#boards a[href='#{@path}']")
    assert {:error, {:live_redirect, %{to: @path}}} = live(conn, "/tasks/board:example%2Frepo")

    view = open!(conn)
    assert has_element?(view, "#no-preview")
    assert has_element?(view, "#schedule", "Only by hand")
    view |> element("#run") |> render_click()
    again(view)
    assert has_element?(view, "#preview[data-preview=open]")
    refute has_element?(view, "#no-preview")
  end

  test "K44-AC1 K44-AC2 the owner sees each change, takes one out, changes one, and accepts", %{
    conn: conn
  } do
    github = github!(for n <- 1..3, do: issue(n, labels: @server))
    preview = preview!()
    [one, two, three] = preview.rows
    view = open!(conn)

    assert has_element?(
             view,
             "[data-item=I1] a[href='https://github.com/example/repo/issues/1']",
             "Item 1"
           )

    assert has_element?(view, "#row-#{one.id}[data-sure=true] [data-before]", "empty")
    assert has_element?(view, select(one) <> " option[selected]", "Server v1")
    assert has_element?(view, "#row-#{one.id}", "component:server")
    assert has_element?(view, "#counts-milestone [data-count='Server v1'] td:last-child", "3")
    assert has_element?(view, "#accept", "Change 3 items on GitHub")

    rows = %{
      one.id => %{"on" => "true", "value" => "Server v1"},
      two.id => %{"on" => "true", "value" => "Tooling"},
      three.id => %{"on" => "false", "value" => "Server v1"}
    }

    params = %{"preview" => preview.id, "rows" => rows}
    view |> element("#preview-form") |> render_change(params)
    assert has_element?(view, "#accept", "Change 2 items on GitHub")
    refute has_element?(view, box(three) <> "[checked]")
    assert has_element?(view, "#counts-milestone [data-count=Tooling] td:last-child", "1")

    # The page reads the state again, and the selection stays.
    send(view.pid, :refresh)
    assert has_element?(view, "#accept", "Change 2 items on GitHub")
    assert changes(github) == []

    view |> element("#preview-form") |> render_submit(params)
    again(view)
    assert for(n <- 1..3, do: item(github, "I#{n}").milestone) == ["Server v1", "Tooling", nil]
    assert has_element?(view, "#last-run[data-run=done]", "2 changed, 1 left out")
    assert has_element?(view, "[data-click=Change]", "from this computer")
    assert has_element?(view, "[data-left-out=I3]")

    view |> element("[data-left-out=I3] button") |> render_click()
    refute has_element?(view, "#left-out")
    view |> element("#take-back-#{preview.id}") |> render_click()
    again(view)
    assert item(github, "I1").milestone == nil
    assert has_element?(view, "#result-#{one.id}[data-back=back]", "taken back")
    refute has_element?(view, "#take-back-#{preview.id}")
  end

  test "two windows: an old page changes nothing, and shows the new preview", %{conn: conn} do
    github = github!([issue(1, labels: @server)])
    old = preview!()
    view = open!(conn)
    :sys.suspend(view.pid)
    new = preview!()
    :sys.resume(view.pid)
    rows = %{hd(old.rows).id => %{"on" => "true", "value" => "Server v1"}}
    render_submit(element(view, "#preview-form"), %{"preview" => old.id, "rows" => rows})
    assert has_element?(view, "#flash-error", "The preview changed")
    assert has_element?(view, "#row-#{hd(new.rows).id}")
    assert changes(github) == []
  end

  test "K44-AC9 K44-AC10 only what is sure and fills an empty field is selected", %{conn: conn} do
    rules =
      rules(%{
        "text_from" => [],
        "stale" => %{"from" => ["In Progress"], "days" => 7, "to" => "Stale"},
        "assignee" => %{"remove_in" => ["Stale"]}
      })

    items = [
      issue(1, labels: @server),
      issue(2, labels: @server ++ ["component:tooling"]),
      issue(3, status: "In Progress", assignees: ["ann"], milestone: "Tooling")
    ]

    github!(items, rules: rules)
    preview = preview!()
    view = open!(conn)

    [sure, open, status, person] =
      for {id, key} <- [
            {"I1", "milestone"},
            {"I2", "milestone"},
            {"I3", "status"},
            {"I3", "assignee"}
          ],
          do: row_of(preview, id, key)

    assert has_element?(view, box(sure) <> "[checked]")
    assert has_element?(view, box(open) <> "[disabled]")

    assert has_element?(
             view,
             "#row-#{open.id}[data-sure=false]",
             "Its labels lead to Server v1 and Tooling"
           )

    assert has_element?(view, "#row-#{status.id}[data-mark=replaces]", "replaces a value")
    assert has_element?(view, "#row-#{person.id}[data-mark=removes]", "removes a value")
    refute has_element?(view, box(status) <> "[checked]")
    # The assignee goes only together with the status.
    assert has_element?(view, box(person) <> "[disabled]")
    assert has_element?(view, "#accept", "Change 1 item on GitHub")

    form = element(view, "#preview-form")
    value = &%{"on" => &1, "value" => &2}
    # The owner selects a value, and this selects the row.
    rows = %{open.id => %{"value" => "Tooling"}, sure.id => value.("true", "Server v1")}
    render_change(form, %{"rows" => Map.put(rows, status.id, value.("true", "Stale"))})
    assert has_element?(view, box(open) <> "[checked]")
    refute has_element?(view, box(person) <> "[disabled]")
    rows = %{status.id => value.("true", "Stale"), person.id => %{"on" => "true"}}
    render_change(form, %{"rows" => rows})
    assert has_element?(view, box(person) <> "[checked]")
    # With another status, the rule for the assignee does not apply.
    render_change(form, %{"rows" => Map.put(rows, status.id, value.("true", "Blocked"))})
    refute has_element?(view, box(person) <> "[checked]")

    view |> element("#select-none") |> render_click()
    assert has_element?(view, "#accept[disabled]", "Change 0 items on GitHub")
    view |> element("#select-all") |> render_click()
    assert has_element?(view, box(sure) <> "[checked]")
    refute has_element?(view, box(status) <> "[checked]")
  end

  test "K44-AC12 what GitHub does not have is named, and cannot be selected", %{conn: conn} do
    milestones = [%{"name" => "Not there", "labels" => @server}]

    github!([issue(1, labels: @server, on_board: false)],
      rules: rules(%{"milestones" => milestones, "status" => %{"missing" => "Todo"}})
    )

    preview = preview!()
    view = open!(conn)
    assert has_element?(view, "#missing [data-missing='Not there']")
    assert has_element?(view, "#off-board", "#1")
    assert has_element?(view, box(hd(preview.rows)) <> "[disabled]")
    assert has_element?(view, "#accept[disabled]")
  end

  test "K44-AC6 without the access of K17, the page shows all and changes nothing", %{conn: conn} do
    github = github!([issue(1, labels: @server)])
    preview = preview!()
    view = conn |> put_req_header("x-forwarded-for", "100.64.0.9") |> open!()
    assert has_element?(view, "#not-allowed")
    for id <- ~w(run accept leave-out select-all), do: refute(has_element?(view, "#" <> id))
    rows = %{hd(preview.rows).id => %{"on" => "true", "value" => "Server v1"}}

    values = %{
      "id" => preview.id,
      "preview" => preview.id,
      "rows" => rows,
      "text" => ~s({"schema_version": 1})
    }

    for event <- ~w(accept rest take-back leave-out rules run show-again) do
      render_hook(view, "lv:clear-flash", %{})
      render_hook(view, event, values)
      assert has_element?(view, "#flash-error", "Koba does not know you")
    end

    assert Upkeep.current("example/repo").state == "open"
    assert Upkeep.own_rules("example/repo") == nil
    assert changes(github) == []
  end

  test "K44-AC8 a run that stopped says what is done, and does the rest", %{conn: conn} do
    github = github!(for n <- 1..3, do: issue(n, labels: @server))
    preview = preview!()

    set(github,
      break: fn
        "mutation " <> _, _, 2 -> :down
        _, _, _ -> nil
      end
    )

    Koba.BoardFixture.accept!(preview)
    view = open!(conn)

    assert has_element?(
             view,
             "#last-run[data-run=stopped]",
             "1 changed, 1 no answer, 1 not started"
           )

    assert has_element?(view, "#last-run [data-stopped]", "GitHub did not answer")
    # One time is enough.
    refute has_element?(view, "#board-error")
    set(github, break: fn _, _, _ -> nil end)
    view |> element("#rest-#{preview.id}") |> render_click()
    again(view)
    assert has_element?(view, "#last-run[data-run=done]", "3 changed")
    refute has_element?(view, "#rest-#{preview.id}")
  end

  # GitHub answers these requests only after `:go`, so the test can look at the page during the work.
  defp hold(github, operation \\ "mutation ") do
    test = self()

    set(github,
      break: fn name, _, _ ->
        if String.starts_with?(name, operation) do
          send(test, {:held, self()})

          receive do
            :go -> nil
          after
            4_000 -> nil
          end
        end
      end
    )
  end

  test "Show again is off while Koba makes a preview", %{conn: conn} do
    github = github!([issue(1, labels: @server)])
    :ok = Upkeep.leave_out(preview!().id, "this computer")
    view = open!(conn)
    button = "[data-left-out=I1] button"
    assert has_element?(view, button <> ":not([disabled])")

    hold(github, "BoardIssues")
    view |> element("#run") |> render_click()
    assert_receive {:held, held}, 5_000
    send(view.pid, :refresh)
    assert has_element?(view, button <> "[disabled]")
    # A click from an old page.
    render_hook(view, "show-again", %{"id" => "I1"})
    assert has_element?(view, "#flash-error", "Koba works on this board now")
    assert has_element?(view, "[data-left-out=I1]")

    send(held, :go)
    again(view)
    assert has_element?(view, button <> ":not([disabled])")
  end

  for {button, name} <- [{"rest", "Do the rest"}, {"take-back", "Take back"}] do
    test "K44-AC7 K44-AC8 #{name} on an earlier run shows its work and its Stop button", %{
      conn: conn
    } do
      github = github!(for n <- 1..3, do: issue(n, labels: @server))
      preview = preview!()

      set(github,
        break: fn
          "mutation " <> _, _, 2 -> :down
          _, _, _ -> nil
        end
      )

      Koba.BoardFixture.accept!(preview)
      set(github, break: fn _, _, _ -> nil end)
      preview!()
      view = open!(conn)
      assert has_element?(view, "#progress [data-task-state=done]")
      refute has_element?(view, "#stop")

      hold(github)
      view |> element("##{unquote(button)}-#{preview.id}") |> render_click()
      assert_receive {:held, held}, 5_000
      send(view.pid, :refresh)
      assert has_element?(view, "#progress [data-task-state=running]")
      step = if unquote(button) == "rest", do: "run", else: "back"
      assert has_element?(view, "#progress [data-step=#{step}]", ": running")
      {:ok, tasks, _html} = live(conn, "/tasks")
      assert has_element?(tasks, "#boards [data-task-state=running]")

      view |> element("#stop") |> render_click()
      send(held, :go)
      again(view)
      refute has_element?(view, "#stop")
      earlier = Enum.find(Upkeep.runs("example/repo"), &(&1.id == preview.id))
      assert if(unquote(button) == "rest", do: earlier.state, else: earlier.back) == "stopped"
    end
  end

  test "K44-AC15 the owner changes and accepts the draft, and gets the text for the file", %{
    conn: conn
  } do
    github = github!([issue(1, labels: @server)], github: [files: %{}])
    Repo.insert!(%OwnRules{repository: "example/repo", draft: ~s({"schema_version": 1}\n)})
    view = open!(conn)
    assert has_element?(view, "#rules[data-accepted=false] #rules-text", "schema_version")
    refute has_element?(view, "#preview")

    view
    |> form("#rules-form", text: ~s({"schema_version": 1, "milestone": []}))
    |> render_submit()

    assert has_element?(view, "#rules-error", "milestone")
    # The text of the owner stays.
    assert has_element?(view, "#rules-text", ~s("milestone": []))

    view |> form("#rules-form", text: Jason.encode!(rules())) |> render_submit()
    assert has_element?(view, "#rules[data-accepted=true]", ".koba/board.json")
    refute has_element?(view, "#rules-error")
    view |> element("#run") |> render_click()
    again(view)
    assert has_element?(view, "#preview[data-preview=open]")
    assert has_element?(view, "#rules-text", "Server v1")
    assert changes(github) == []
  end

  test "K44-AC15 when the repository has the file, the page does not ask for other rules", %{
    conn: conn
  } do
    github = github!([issue(1, labels: @server)], github: [files: %{}])
    Repo.insert!(%OwnRules{repository: "example/repo", draft: ~s({"schema_version": 1}\n)})
    view = open!(conn)
    assert has_element?(view, "#rules")

    # Also a file with an error counts.
    set(github, files: %{".koba/board.json" => "{"})
    view |> element("#run") |> render_click()
    again(view)
    refute has_element?(view, "#rules")
    assert has_element?(view, "#no-preview")

    # A window that is still open cannot accept them.
    render_hook(view, "rules", %{"text" => Jason.encode!(rules())})
    assert Upkeep.own_rules("example/repo").accepted_at == nil

    set(github, files: %{".koba/board.json" => Jason.encode!(rules())})
    view |> element("#run") |> render_click()
    again(view)
    refute has_element?(view, "#rules")
    assert has_element?(view, "#preview[data-preview=open]")

    # Without the file, the rules of this Koba are there again.
    set(github, files: %{})
    view |> element("#run") |> render_click()
    again(view)
    assert has_element?(view, "#rules-text", "schema_version")
  end

  test "koba.json loses the board while its page is open", %{conn: conn} do
    github = github!([issue(1, labels: @server)])
    preview = preview!()
    view = open!(conn)
    config!(nil)
    assert Upkeep.task("example/repo") == nil
    refute Upkeep.busy?("example/repo")
    send(view.pid, :workspace_observed)
    assert has_element?(view, "#preview[data-preview=open]")
    rows = %{hd(preview.rows).id => %{"on" => "true", "value" => "Server v1"}}
    render_submit(element(view, "#preview-form"), %{"preview" => preview.id, "rows" => rows})
    assert has_element?(view, "#flash-error", "no longer in koba.json")
    view |> element("#run") |> render_click()
    assert has_element?(view, "#flash-error", "no longer in koba.json")
    assert Koba.Tasks.queue() == []
    assert changes(github) == []
  end

  test "an empty preview says so, and a repository without a board has no page", %{conn: conn} do
    github!([issue(1, milestone: "Tooling")])
    preview!()
    view = open!(conn)
    assert has_element?(view, "#nothing")
    refute has_element?(view, "#accept")
    assert {:error, {:live_redirect, %{to: "/tasks"}}} = live(conn, "/boards/example/other")
  end
end
