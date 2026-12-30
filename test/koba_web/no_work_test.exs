defmodule KobaWeb.NoWorkTest do
  @moduledoc """
  A server starts no agent and no program, also when the owner sends each event of each page. See
  `docs/specs/k36-sign-in-to-the-server.md`.
  """
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture, except: [server!: 0, server!: 1, server!: 2, server!: 3]
  import Koba.ServerFixture
  import Phoenix.LiveViewTest

  alias Koba.{Computers, Repo, ServerMode}
  alias Koba.Planner.{Item, Plan}
  alias Koba.Tasks.{Alert, Run}

  @moduletag :capture_log

  # What the owner can do there: look at more, read the tickets, and change the computers.
  @reads ~w(select more log open-span open-all open-item cancel search read_now notices-open notices-close
           notice-done notices-done toggle-work-panel more-work search-work notify-by notify-try computer proof more-changes cleanup-cancel filter
           preview hide-preview workspace kind)
  # A step and the end of a record of recovery go to the computer, or change only a record of Koba.
  @computers ~w(open close add read read-folder remove step-start end-recovery)
  # The settings are data of Koba. A change of them starts no program, so the owner of a server can make it.
  @settings ~w(edit cancel group-create group-change group-delete schedule)
  # The accounts are for a server: the passkeys, the invites, the guests, and the sessions (#57).
  @accounts ~w(add-passkey passkey-created passkey-failed remove-passkey new-recovery hide-recovery end-session
              invite-person new-invite passkey-used hide-invite revoke-invite answer remove-person projects
              remove-account)
  # These pages have no hook for the work or for the notifications.
  @alone [KobaWeb.AccountLive, KobaWeb.GuestLive]
  @programs ~w(git gh rex claude codex perl sh bash env iostat vmstat entire mise curl osascript docker
               terminal-notifier open)

  setup {Koba.FolderFixture, :folder}

  setup %{conn: conn, tmp_dir: root} do
    home!()
    start_supervised!(Koba.Jido)
    start_supervised!(Koba.Computers.Connections)

    # A false program writes its start.
    bin = Path.join(root, "bin")
    File.mkdir!(bin)
    starts = Path.join(root, "starts")

    for name <- @programs do
      File.write!(Path.join(bin, name), "#!/bin/sh\necho #{name} >> '#{starts}'\n")
      File.chmod!(Path.join(bin, name), 0o755)
    end

    before = Map.take(System.get_env(), ~w(PATH GITHUB_TOKEN LINEAR_API_KEY))
    System.delete_env("GITHUB_TOKEN")
    System.delete_env("LINEAR_API_KEY")
    System.put_env("PATH", bin <> ":" <> before["PATH"])
    work = Application.get_env(:koba, :work_environment)
    path = {"PATH", System.get_env("PATH")}
    Application.put_env(:koba, :work_environment, [path | work])

    on_exit(fn ->
      System.put_env(before)
      Application.put_env(:koba, :work_environment, work)
    end)

    {_, 0} = System.cmd("gh", [])
    assert File.read!(starts) == "gh\n"
    File.rm!(starts)

    server!()
    observe!([issue(7), issue(8)])
    %{conn: visitor(conn, session!()), starts: starts, data: data!()}
  end

  # Something on each page, so that each button could be there.
  defp data! do
    now = DateTime.utc_now(:second)
    run = run!(7, [mode: "steps", state: "asks", finished_at: nil], [{7, "claude", "done", []}])
    run!(8, state: "failed", finished_at: now)
    question = ask!(run)
    plan = %Plan{repository: "example/repo", prompt: "Idea", state: "ready", created_at: now}
    plan = Repo.insert!(plan)

    for state <- ~w(draft unsure backlog),
        do:
          Repo.insert!(%Item{
            plan_id: plan.id,
            position: 1,
            title: state,
            spec: "a",
            plan_text: "b",
            state: state
          })

    task = %Run{task_id: "read-tickets", state: "failed", trigger: "manual"}
    task = Repo.insert!(%{task | started_at: now, finished_at: now})
    alert = %Alert{task_id: "read-tickets", run_id: task.id, kind: "slower", subject: "a"}
    alert = Repo.insert!(%{alert | text: "It is slow", created_at: now})
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    code = code.text |> String.replace("-", "") |> Computers.hash()
    {:ok, computer} = Computers.add(code, Computers.hash("key"), DateTime.utc_now())
    %{run: run, question: question, plan: plan, alert: alert, computer: computer}
  end

  # The pages of the router with a path that has data.
  defp pages(data) do
    for %{metadata: %{phoenix_live_view: {module, _, _, _}}, path: path} <-
          KobaWeb.Router.__routes__(),
        # The third one only goes to another page. K45: the page about Jido has the status 404 on a server.
        # The page of a Dependabot task goes to Tasks, because this workspace has no such task.
        module not in [
          KobaWeb.SessionsLive,
          KobaWeb.SessionLive,
          KobaWeb.NoticeLive,
          KobaWeb.JidoLive,
          KobaWeb.DependabotLive
        ] and
          inspect(module) =~ "KobaWeb" do
      path =
        case path do
          "/tasks/:id" -> "/tasks/read-tickets"
          "/boards/:owner/:name" -> "/boards/example/repo"
          "/computers/:id" -> "/computers/#{data.computer}"
          "/tickets/" <> _ -> "/tickets/example/repo/7"
          path -> path
        end

      {module, path}
    end
  end

  # The names of the events in the code of a page and of the hook that each page has.
  defp events(module) do
    file = module |> Module.split() |> List.last() |> Macro.underscore()

    hooks = if module in @alone, do: [], else: ["work_hook.ex", "notice_hook.ex"]

    for file <- ["live/#{file}.ex" | hooks],
        code = File.read!("lib/koba_web/" <> file),
        [head] <- Regex.scan(~r/defp? (?:handle_)?event\(.*?(?:, do:|\bdo\b)/s, code),
        [_, name] <- Regex.scan(~r/"([a-z_-]+)"/, name_part(head)),
        # The start of a name that has more than one end.
        name not in ["work-", "plan-", "step-"],
        uniq: true,
        do: name
  end

  # The first argument, or the list of a guard.
  defp name_part(head) do
    case Regex.run(~r/event in (\[[^\]]*\])/, head) do
      [_, list] -> list
      nil -> head |> String.split(",", parts: 2) |> hd()
    end
  end

  # More than each event needs.
  defp values(data, id) do
    %{
      "id" => id,
      "run" => data.run.id,
      "record" => to_string(data.plan.id),
      "repository" => "example/repo",
      "repo" => "",
      "number" => "7",
      "key" => "1",
      "allow" => "true",
      "question" => "1",
      "answer" => "yes",
      "step" => "1",
      "text" => "text",
      "status" => "todo",
      "target" => "github",
      "q" => "a",
      "panel" => "filters",
      "workspace_repository" => %{
        "id" => id,
        "version" => "1",
        "root" => "local",
        "repository" => "example/repo"
      },
      "find" => %{"repo" => "", "q" => "a"},
      "folder" => "work/one",
      "setting" => %{"place" => "rex", "server" => ""},
      "start" => %{"place" => "headless", "kind" => "feat"},
      "computer" => %{"name" => "two"},
      "on" => "true",
      # What shows a notification. The owner of a server can select it there, as "notice-done".
      "way" => "browser",
      "index" => "0",
      "name" => "one",
      "login" => "person",
      "account" => "1"
    }
  end

  defp text(view) do
    if has_element?(view, "#flash-error"),
      do: view |> element("#flash-error") |> render(),
      else: "no error"
  end

  defp free("/settings"), do: @settings ++ @reads
  # The simulator changes only its invented data, and it is off without `KOBA_SIMULATE`.
  defp free("/simulator"), do: ["reset" | @reads]
  defp free("/account" <> _), do: @accounts ++ @reads
  defp free("/computers" <> _), do: @computers ++ @reads
  defp free(_path), do: @reads

  test "K36-AC16 no event of a page starts a program", %{conn: conn, data: data} = context do
    pages = pages(data)
    assert length(pages) > 12
    sent = for {module, path} <- pages, name <- events(module), do: {path, name}
    assert {"/tasks", "run"} in sent
    assert {"/tasks/read-tickets", "dry-run"} in sent
    # K44-AC20 the page of a board has no action there.
    for name <- ~w(run accept rest take-back rules),
        do: assert({"/boards/example/repo", name} in sent)

    assert {"/plan", "plan-start"} in sent
    assert {"/agents", "start-server"} in sent
    assert {"/tickets/example/repo/7", "work-start"} in sent

    # One page for all of its events. The test below removes the computer.
    for {path, names} <- Enum.group_by(sent, &elem(&1, 0), &elem(&1, 1)) do
      {:ok, view, _html} = live(conn, path)
      free = free(path)

      for name <- names -- ["remove"], id <- ["1", data.run.id], id == "1" or name =~ "work-" do
        render_hook(view, "lv:clear-flash", %{})
        refute has_element?(view, "#flash-error")
        result = render_hook(view, name, values(data, id))

        cond do
          name in free -> :ok
          is_binary(result) -> assert text(view) =~ ServerMode.text(), "#{path} #{name}"
          true -> flunk("#{path} #{name}: #{inspect(result)}")
        end
      end
    end

    refute File.exists?(context.starts)
    assert %{state: "asks", finished_at: nil} = Repo.reload(data.run)
    assert Repo.reload(data.plan)
    assert Repo.reload(data.alert).resolved_at == nil
    assert Repo.aggregate(Item, :count) == 3
    assert Repo.aggregate(Koba.Work.Run, :count) == 2
  end

  test "K38-AC13 a run on Rex has no button for its tabs, and Koba asks Rex nothing", context do
    tab = [window: "w1", block: "block:t1"]
    fields = [mode: "steps", place: "rex", session: "session:1", block: "block:t1"]
    Repo.delete!(context.data.run)
    run = run!(7, fields, [{7, "claude", "working", tab}])
    {:ok, view, _html} = live(context.conn, "/tickets/example/repo/7")
    assert has_element?(view, "#run-step-7 span", "works now")
    refute has_element?(view, "button[phx-click=work-show]")

    for more <- [%{}, %{"step" => "7"}] do
      render_hook(view, "lv:clear-flash", %{})
      render_hook(view, "work-show", Map.put(more, "id", run.id))
      assert text(view) =~ ServerMode.text()
    end

    Koba.Work.broadcast()
    # `Koba.Command` starts no program here, and the page does not even ask for one.
    assert :sys.get_state(view.pid).socket.assigns.work.tabs == nil
    refute File.exists?(context.starts)
  end

  test "K36-AC17 the pages have the text, and no button that they refuse", context do
    notice =
      ~w(/plan /agents /tasks /tasks/read-tickets /boards/example/repo /steps /computers
         /tickets/example/repo/7)

    for {_module, path} <- pages(context.data) do
      {:ok, view, _html} = live(context.conn, path)
      if path in notice, do: assert(has_element?(view, "#no-work-here", ServerMode.text()), path)
      html = view |> render() |> LazyHTML.from_fragment()

      buttons =
        for name <- ~w(phx-click phx-submit phx-change),
            value <- html |> LazyHTML.query("[#{name}]") |> LazyHTML.attribute(name),
            # A change in the browser only.
            not String.starts_with?(value, "["),
            do: value

      free = free(path)
      # A form of a draft without a button, and it is off.
      assert (Enum.uniq(buttons) -- free) -- ~w(plan-edit plan-add) == [],
             "#{path}: #{inspect(Enum.uniq(buttons) -- free)}"

      refute render(view) =~ "Koba does not know you", path
    end

    {:ok, view, _html} = live(context.conn, "/plan")
    assert has_element?(view, "[data-item-state=draft] > fieldset[disabled]")
    refute has_element?(view, "[data-item-state=draft] button")
    {:ok, view, _html} = live(context.conn, "/tickets")
    assert has_element?(view, "button[phx-click=read_now]")
  end

  test "K44-AC20 a server has no task for a board, and refuses its actions", %{tmp_dir: root} do
    config = %{schema_version: 1, repositories: [%{repository: "example/repo", board: %{}}]}
    file = Path.join(root, "koba.json")
    File.write!(file, Jason.encode!(config))
    :ok = Koba.Workspace.read_config(file)
    assert Koba.Tasks.boards() == []
    assert Koba.Upkeep.task("example/repo") == nil
    refusal = {:error, ServerMode.text()}

    assert Koba.Upkeep.accept_rules("example/repo", ~s({"schema_version": 1}), "a person") ==
             refusal

    assert Koba.Upkeep.show_again("example/repo", "I1") == refusal

    run = Koba.Tasks.open("board:example/repo", "manual")

    preview = %Koba.Upkeep.Preview{
      repository: "example/repo",
      task_run_id: run.id,
      state: "open",
      rules: %{},
      digest: "a",
      counts: %{},
      options: %{},
      created_at: DateTime.utc_now(:second)
    }

    preview = Repo.insert!(preview)
    assert Koba.Upkeep.accept(preview.id, %{}, "a person") == refusal
    assert Koba.Upkeep.rest(preview.id, "a person") == refusal
    assert Koba.Upkeep.take_back(preview.id, "a person") == refusal
    assert Koba.Upkeep.leave_out(preview.id, "a person") == refusal
  end

  test "K36-AC17 the owner adds, reads, and removes a computer", %{conn: conn, data: data} do
    {:ok, view, _html} = live(conn, "/computers")
    assert has_element?(view, "#this-computer", "This server")
    view |> element("#add-computer") |> render_click()
    assert has_element?(view, "#add-computer-dialog", origin())
    view |> form("#add-computer-form", computer: %{name: "two"}) |> render_submit()
    assert has_element?(view, "#computer-code", "two")

    {:ok, view, _html} = live(conn, "/computers/#{data.computer}")
    assert render_hook(view, "read", %{}) =~ "The computer is not connected"
    view |> element("#remove-yes") |> render_click()
    assert_redirect(view, "/computers")
    assert Computers.list() == []
  end

  test "K36-AC17 the agent sessions stay on their computers", %{conn: conn} do
    Application.put_env(:koba, :transcript_access, "person")
    on_exit(fn -> Application.delete_env(:koba, :transcript_access) end)

    for path <- ["/sessions", "/sessions/a", "/sessions/a/transcript"],
        headers <- [
          [],
          [{"tailscale-user-login", "owner@example.test"}, {"x-forwarded-for", "a"}]
        ] do
      conn = Enum.reduce(headers, conn, fn {n, v}, conn -> put_req_header(conn, n, v) end)
      page = conn |> get(path) |> html_response(403) |> LazyHTML.from_document()
      text = page |> LazyHTML.query("#sessions-on-computers") |> LazyHTML.text()
      assert text =~ "Agent sessions stay on their computers"
      assert page |> LazyHTML.query("#sessions-refused") |> Enum.to_list() == []
    end
  end

  test "K36-AC16 the API and MCP refuse each action", %{conn: conn, data: data} = context do
    conn =
      conn
      |> put_req_header("origin", origin())
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")

    for {path, body} <- [
          {"/api/tickets/example/repo/7/start", %{}},
          {"/api/tickets/example/repo/99/start", %{}},
          {"/api/tickets/example/repo/7/stop", %{}},
          {"/api/questions/1/answer", %{answer: "yes"}}
        ] do
      answer = conn |> post(path, Jason.encode!(body)) |> json_response(409)
      assert answer == %{"error" => %{"code" => "no_work_here", "text" => ServerMode.text()}}
    end

    input = %{input: %{repository: "example/repo", number: "8"}}

    call = %{
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: %{name: "start", arguments: input}
    }

    answer = post(conn, "/api/mcp", Jason.encode!(call))
    assert answer.status == 200
    assert answer.resp_body =~ "no_work_here: " <> ServerMode.text()

    refute File.exists?(context.starts)
    assert Repo.reload(data.run).finished_at == nil
  end

  test "K36-AC16 the regular reads start no program", %{starts: starts, tmp_dir: root} do
    before = Application.get_env(:koba, :config_file)
    file = Path.join(root, "koba.json")

    File.write!(
      file,
      ~s({"schema_version": 1, "github_owners": ["example"], "repositories": [{"repository": "example/repo"}]})
    )

    Application.put_env(:koba, :config_file, file)
    on_exit(fn -> restore(:config_file, before) end)

    for poller <- [Koba.Workspace.Poller, Koba.Observer.Poller, Koba.Pulls.Poller] do
      pid = start_supervised!(poller)
      _ = :sys.get_state(pid, 20_000)
    end

    assert %{repositories: [%{repository: "example/repo", local?: false}], config_error: nil} =
             Koba.Workspace.report()

    refute File.exists?(starts)
  end

  defp restore(name, nil), do: Application.delete_env(:koba, name)
  defp restore(name, value), do: Application.put_env(:koba, name, value)
end
