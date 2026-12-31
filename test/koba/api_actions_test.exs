defmodule Koba.ApiActionsTest do
  @moduledoc "What a program can do in Koba. See `docs/specs/k84-act-through-mcp.md`."
  use Koba.DataCase, async: false

  import Koba.AgentFixture, except: [ask!: 1, ask!: 2]
  import Koba.ApiFixture

  alias Koba.Api.{Actions, Key, Tools}
  alias Koba.{Computers, Repo, Work}
  alias Koba.Planner.{Item, Plan}
  alias Koba.Work.{Questions, Queue, QueueLine, Run, Steps}

  @ticket %{"repository" => "example/repo", "number" => "1"}

  # A new button needs an action, or a line in one of the two other lists.
  @buttons [
    {"start", ~w(work/work-start)},
    {"stop", ~w(work/work-stop)},
    {"say", ~w(work/work-say)},
    {"pause", ~w(work/work-pause)},
    {"continue", ~w(work/work-continue)},
    {"continue_held", ~w(work/work-continue-held)},
    {"pause_all", ~w(work/work-pause-all)},
    {"continue_all", ~w(work/work-continue-all)},
    {"set_aside", ~w(work/work-aside)},
    {"bring_back", ~w(work/work-back)},
    {"update", ~w(work/work-update)},
    {"answer", ~w(work/work-answer)},
    {"show_in_rex", ~w(work/work-show)},
    {"rex_check", ~w(ticket/check-location)},
    # The page of a ticket reads only that ticket. The tool `ticket` does that with `now` (K90).
    {"read_tickets", ~w(tickets/read_now ticket/read_now)},
    {"queue_add", ~w(work/work-start)},
    {"queue_start", ~w(agents/queue-start)},
    {"queue_pause", ~w(agents/queue-pause)},
    {"queue_move", ~w(agents/queue-move)},
    {"queue_due", ~w(agents/queue-due)},
    {"queue_again", ~w(agents/queue-again)},
    {"queue_remove", ~w(agents/queue-remove)},
    {"queue_cost", ~w(agents/queue-cost)},
    {"release_add", ~w(releases/release-add)},
    # A release that waits is a line of the queue, with the same buttons.
    {"release_move", ~w(agents/queue-move)},
    {"release_due", ~w(agents/queue-due)},
    {"release_again", ~w(releases/release-again)},
    {"release_remove", ~w(agents/release-remove releases/release-remove)},
    # The same button also turns the automatic releases on. Only the page does that.
    {"release_automatic_off", ~w(releases/release-automatic)},
    {"releases_read", ~w(releases/read)},
    {"target_again", ~w(work/work-target-again)},
    {"demo_make", ~w(releases/demo-make)},
    {"fault_add", ~w(releases/fault-add)},
    {"agents_place", ~w(agents/save)},
    {"agents_folder", ~w(agents/save)},
    {"agents_limits", ~w(agents/save-heavy)},
    {"rex_start", ~w(agents/start-server)},
    {"model", ~w(models/save)},
    {"short_reviews", ~w(models/save)},
    {"profile_choice", ~w(models/save-choice)},
    {"profile_preview", ~w(models/preview)},
    {"step_save", ~w(steps/save)},
    {"step_reset", ~w(steps/reset)},
    {"plan_start", ~w(plan/plan-start)},
    {"plan_revise", ~w(plan/plan-revise)},
    {"plan_again", ~w(plan/plan-again)},
    {"plan_edit", ~w(plan/plan-edit)},
    {"plan_add", ~w(plan/plan-add)},
    {"plan_todo", ~w(plan/plan-todo)},
    {"plan_drop", ~w(plan/plan-drop)},
    {"plan_close", ~w(plan/plan-close)},
    # The page triage can also start a dry run. The action has no field for it.
    # The page of Dependabot can also start a dry run. The task of a board starts as each other task.
    {"task_run", ~w(tasks/run task/run runs_review/run triage/run board/run dependabot/run)},
    {"review_now", ~w(repositories/review-now)},
    {"task_stop", ~w(task/stop board/stop)},
    {"task_pause", ~w(task/pause)},
    {"task_step", ~w(task/dry-run task/publish task/step)},
    {"task_unqueue", ~w(tasks/unqueue task/unqueue)},
    {"warning_dismiss", ~w(tasks/dismiss task/dismiss board/dismiss)},
    {"triage_ticket", ~w(triage/ticket)},
    {"triage_ignore", ~w(triage/ignore)},
    {"fix", ~w(tasks/fix tasks/finding)},
    {"finding_draft", ~w(tasks/draft tasks/finding)},
    {"notification_draft", ~w(notices/draft)},
    {"slow_draft", ~w(slow/draft)},
    {"notification_done", ~w(notice/notice-done)},
    {"notifications_done", ~w(notice/notices-done)},
    {"discord", ~w(notices/discord)},
    {"discord_again", ~w(notices/discord-again)},
    {"computer_add", ~w(computers/add)},
    {"computer_read", ~w(computer/read computer/read-folder)},
    {"computer_remove", ~w(computer/remove)},
    {"computer_step_start", ~w(computer/step-start)},
    # The event "step-" has three ends: follow, text, and stop. No action follows a step.
    {"computer_step_text", ~w(computer/step-)},
    {"computer_step_stop", ~w(computer/step-)},
    # Without confirm, the action names what can go, as the preview of the page does.
    {"cleanup_remove", ~w(tickets/cleanup-preview tickets/cleanup-remove)},
    {"computer_recovery_end", ~w(computer/end-recovery)},
    {"environment_create", ~w(computers/environment-create)},
    {"environment_sleep", ~w(computers/environment-sleep)},
    {"environment_wake", ~w(computers/environment-wake)},
    {"environment_remove", ~w(computers/environment-remove)},
    {"environment_leftover_remove", ~w(computers/leftover-remove)},
    {"environment_image_remove", ~w(computers/image-remove)},
    {"environment_settings", ~w(computers/environment-settings)},
    {"draft_keep", ~w(stalls_component/keep)},
    {"draft_discard", ~w(stalls_component/discard)},
    {"memory_correct", ~w(memory/correct)},
    {"memory_delete", ~w(memory/delete)},
    {"fields_run", ~w(fields/run)},
    {"outbox_send", ~w(outbox/send)},
    {"outbox_end", ~w(outbox/end)},
    {"outbox_again", ~w(outbox/again)}
  ]
  @views ~w(account/hide-recovery account/passkey-failed accounts/hide-invite accounts/passkey-failed
            agents/computer inbox/hide-preview inbox/kind inbox/preview inbox/workspace sessions/computer
            tickets/computer board/all board/choose board/none computers/close computers/more computers/open computers/search
            home/more home/more-changes home/more-work home/search-work home/toggle-work-panel memory/select
            models/edit-profile models/new-profile notice/notices-close notice/notices-open notice/notify-try
            plan/plan-text projects/preview releases/filter repositories/clear-preview repositories/edit-preview
            repositories/preview repositories/select repositories/workspace-repository repository_tasks/search
            session/again session/close session/earlier session/expand session/filter session/inside session/jump
            session/later session/open session/save sessions/more sessions/select settings/cancel settings/edit slow/proof
            steps/select task/cancel task/choice-change task/log task/more task/open-all task/open-item
            task/open-span tickets/cleanup-cancel work/work-again work/work-change work/work-close work/work-hide
            work/work-open work/work-screen)

  setup do
    start_supervised!(Koba.Jido)
    start_supervised!(Koba.Computers.Connections)
    root = agents!()
    File.write!(Path.join(root, "hold"), "")
    tracker!([issue(1), issue(2), issue(3)])
    start_supervised!(Koba.Observer.One)
    observe!([issue(1), issue(2), issue(3)])
    on_exit(fn -> File.rm_rf(Path.join(root, "hold")) end)
    :ok = Key.create()
    %{root: root}
  end

  defp act(name, fields \\ %{}), do: Actions.run(name, fields)
  defp ticket(number, more \\ %{}), do: Map.merge(%{@ticket | "number" => number}, more)
  defp waits, do: Enum.map(Queue.view().waits, & &1.line.number)

  test "K84-AC1 each event of a page has its place" do
    events =
      for file <- Path.wildcard("lib/koba_web/**/*.ex"),
          code = File.read!(file),
          page = file |> Path.basename(".ex") |> String.replace(~r/_(live|hook)\z/, ""),
          event <- events(code),
          # The first clause of a page checks the access for all of these.
          event not in ~w(work- plan-),
          uniq: true,
          do: "#{page}/#{event}"

    acts = Enum.flat_map(@buttons, &elem(&1, 1))
    assert Enum.map(@buttons, &elem(&1, 0)) -- Actions.names() == []
    # The pages have no button for it: the page only gives the permission, and has a switch.
    assert Actions.names() -- Enum.map(@buttons, &elem(&1, 0)) == ["stop_push"]
    placed = acts ++ @views ++ Map.keys(Actions.only_page())
    assert length(events) > 80
    assert events -- placed == []
    assert Enum.uniq(placed) -- events == []
    assert Actions.names() == Enum.uniq(Actions.names())
  end

  defp events(code) do
    one = Regex.scan(~r/(?:def handle_event|defp event)\(\s*"([a-z_-]+)"/, code)
    many = Regex.scan(~r/when event in \[([^\]]*)\] do/, code)

    Enum.map(one, &List.last/1) ++
      Enum.flat_map(many, fn [_, list] ->
        ~r/"([a-z_-]+)"/ |> Regex.scan(list) |> Enum.map(&List.last/1)
      end)
  end

  test "K84-AC2 the queue changes as with the buttons, and nothing starts" do
    assert {:ok, %{added: true, queue: "off", due: "today", text: "The queue is paused"}} =
             act(
               "queue_add",
               ticket(1, %{"step" => 3, "message" => "Be quick", "place" => "rex"})
             )

    assert Repo.one(QueueLine).options ==
             %{"step" => "3", "text" => "Be quick", "place" => "rex"}

    assert {:ok, %{added: true, after: 1}} =
             act("queue_add", ticket("2", %{"after" => "1", "due" => "week"}))

    assert {:ok, %{added: false}} = act("queue_add", ticket("1", %{"step" => 9}))
    assert {:ok, _} = act("queue_add", ticket("3"))
    assert waits() == ~w(1 3 2)

    assert {:ok, %{waits: [%{number: 3}, _, _]}} = act("queue_move", ticket("3", %{"to" => "up"}))
    assert waits() == ~w(3 1 2)
    assert {:ok, _} = act("queue_move", ticket("2", %{"to" => "next"}))
    assert waits() == ~w(2 3 1)
    assert {:ok, _} = act("queue_due", ticket("2", %{"due" => "later"}))
    assert waits() == ~w(3 1 2)
    assert {:ok, _} = act("queue_again", ticket("3"))
    assert {:ok, _} = act("queue_remove", ticket("3"))
    assert waits() == ~w(1 2)
    assert {:error, "not_found", _} = act("queue_remove", ticket("3"))

    assert {:error, "not_done", "A ticket cannot wait for itself"} =
             act("queue_add", ticket("3", %{"after" => "3"}))

    assert {:ok, %{cost_limit: 12.5}} = act("queue_cost", %{"dollars" => 12.5})
    assert {:ok, %{cost_limit: nil}} = act("queue_cost", %{"dollars" => 0})
    assert {:ok, %{queue: "on"}} = act("queue_start")
    assert {:ok, %{queue: "off"}} = act("queue_pause")
    assert Repo.aggregate(Run, :count) == 0
  end

  test "K84-AC3 no way around the gate" do
    stopped = [mode: "steps", state: "stopped", finished_at: ~U[2026-12-26 11:00:00Z]]
    run = run!(1, stopped, [{12, "program", "returned", []}])
    ask!(run, %{"reason" => "koba:control"})
    Questions.close(Questions.open(run), "stop", nil)

    assert {:error, "only_page", _} = act("queue_add", ticket("1"))
    assert {:error, "only_page", _} = act("start", ticket("1"))
    assert {:error, "only_page", _} = act("say", ticket("1", %{"message" => "Do it"}))
    assert {:error, "only_page", _} = act("say", ticket("1", %{"step" => 12}))

    # An open question, also one that a program can answer: the message would be words of the owner.
    open = run!(2, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(open)
    assert {:error, "only_page", _} = act("say", ticket("2", %{"message" => "Do it"}))
    assert [_] = Questions.open(open)

    assert {:error, "no_run", _} = act("say", ticket("3", %{"message" => "Do it"}))
    assert {:error, "wrong_arguments", _} = act("say", ticket("3"))
    assert Repo.aggregate(QueueLine, :count) == 0
    assert Repo.aggregate(Run, :count) == 2

    for name <- ~w(accept trust key push allow_push save_profile),
        do: assert({:error, "wrong_arguments", _} = act(name, ticket("1")))
  end

  test "K84-AC3 a message to a run without a question has its source", %{root: root} do
    File.write!(Path.join(root, "silent"), "")
    :ok = Work.save_setting(place: "rex", server: nil, folders: %{})
    assert {:ok, %{started: true, run: %{id: id}}} = act("start", ticket("1"))
    settled(id)
    assert {:ok, _} = act("stop", ticket("1"))
    assert {:ok, _} = act("say", ticket("1", %{"step" => 3, "message" => "Be quick"}))
    settled(id)
    run = Work.get(id)
    assert run.prompt =~ "From the API: Be quick"
    wait_until(fn -> Enum.any?(Koba.Work.Attempts.list(run), &(&1.step == 3)) end)
    :ok = Work.stop(run)
  end

  test "K84-AC3 a program can only take the permission to push away" do
    run =
      run!(1, [mode: "steps", state: "working", may_push: true], [{7, "claude", "working", []}])

    assert {:ok, _} = act("stop_push", ticket("1"))
    refute Work.get(run.id).may_push
    assert {:error, "wrong_arguments", _} = act("stop_push", ticket("1", %{"on" => true}))
  end

  test "K84-AC4 the settings change, and the others stay" do
    assert {:ok, %{models: %{"7" => "opus"}}} = act("model", %{"for" => "7", "model" => "opus"})
    assert {:ok, _} = act("model", %{"for" => "better", "model" => "fable"})
    assert {:ok, %{short_reviews: true}} = act("short_reviews", %{"on" => true})
    assert {:ok, _} = act("model", %{"for" => "7", "model" => "default"})
    assert %{models: %{"better" => "fable"} = models, short_reviews: true} = Work.setting()
    assert map_size(models) == 1

    assert {:ok, %{heavy_steps: 2, load_limit: 90}} =
             act("agents_limits", %{"heavy_steps" => 2, "load" => 90})

    assert {:ok, %{heavy_steps: nil, load_limit: 90}} =
             act("agents_limits", %{"heavy_steps" => 0})

    assert {:ok, _} = act("agents_folder", %{"server" => "studio", "folder" => "/work"})

    assert {:ok, %{server: "studio"}} =
             act("agents_place", %{"place" => "rex", "server" => "studio"})

    assert {:ok, %{place: "headless", server: nil}} =
             act("agents_place", %{"place" => "headless"})

    assert Work.setting().folders == %{"studio" => "/work"}
    assert {:ok, %{servers_with_a_folder: []}} = act("agents_folder", %{"server" => "studio"})
    assert %{"better" => "fable"} = Work.setting().models

    assert {:ok, %{skipped: true}} = act("step_save", %{"step" => 4, "skipped" => true})
    assert Steps.get("", 4).instructions == Steps.default(4)

    own = %{"step" => 4, "repository" => "example/repo", "text" => "Ask first"}
    assert {:ok, %{instructions: "Ask first", skipped: true}} = act("step_save", own)
    assert {:ok, _} = act("step_reset", Map.delete(own, "text"))
    assert {:ok, %{skipped: false}} = act("step_reset", %{"step" => 4})
    assert {:error, "not_found", _} = act("step_save", %{own | "repository" => "example/none"})
  end

  test "K84-AC4 the drafts of a plan" do
    plan =
      Repo.insert!(%Plan{
        repository: "example/repo",
        prompt: "An idea",
        state: "done",
        created_at: DateTime.utc_now(:second)
      })

    draft = %Item{
      plan_id: plan.id,
      title: "One",
      spec: "Spec",
      plan_text: "Plan",
      state: "draft",
      position: 1
    }

    [one, two] = [Repo.insert!(draft), Repo.insert!(draft)]

    assert {:ok, %{title: "Better"}} = act("plan_edit", %{"item" => one.id, "title" => "Better"})
    assert %{spec: "Spec", plan_text: "Plan"} = Repo.get(Item, one.id)
    assert {:ok, _} = act("plan_edit", %{"item" => one.id, "plan_text" => ""})
    assert {:error, "not_done", _} = act("plan_edit", %{"item" => one.id, "parts" => "none"})
    add = %{"item" => one.id, "status" => "todo", "target" => "none"}
    assert {:error, "not_done", "The field target must be" <> _} = act("plan_add", add)
    assert {:ok, _} = act("plan_drop", %{"item" => two.id})
    assert {:error, "not_found", _} = act("plan_drop", %{"item" => two.id})
    assert {:error, "not_done", _} = act("plan_todo", %{"item" => one.id})
    assert {:ok, _} = act("plan_close", %{"plan" => plan.id})
    assert {:error, "not_found", _} = act("plan_again", %{"plan" => plan.id})
  end

  test "K84-AC5 a wrong field changes nothing, and its value is in no text" do
    before = Work.setting()

    for {name, fields} <- [
          {"SECRET", %{}},
          {"queue_add", %{}},
          {"queue_add", ticket("1", %{"SECRET" => 1})},
          {"queue_add", ticket("1", %{"due" => "SECRET"})},
          {"queue_add", ticket("1", %{"step" => "SECRET"})},
          {"queue_add", ticket("1", %{"message" => "SECRET\0"})},
          {"queue_add", ticket(" ")},
          {"queue_add", ["SECRET"]},
          {"queue_cost", %{"dollars" => -1}},
          {"queue_start", %{"SECRET" => true}},
          {"agents_limits", %{"load" => 10_001}},
          {"model", %{"for" => "9", "model" => "opus"}},
          {"model", %{"for" => "7", "model" => "SECRET"}},
          {"short_reviews", %{"on" => "SECRET"}},
          {"step_save", %{"step" => 21, "text" => "SECRET"}}
        ] do
      assert {:error, "wrong_arguments", text} = act(name, fields)
      refute text =~ "SECRET"
    end

    assert Work.setting() == before
    assert Repo.aggregate(QueueLine, :count) == 0
  end

  test "K84-AC6 without confirm, nothing goes away and nothing is sent" do
    computer = Repo.insert!(%Computers.Computer{name: "studio", key_hash: "a"})
    fields = %{"computer" => computer.id}
    assert {:error, "needs_confirm", _} = act("computer_remove", fields)

    assert {:error, "needs_confirm", _} =
             act("computer_remove", Map.put(fields, "confirm", false))

    assert Computers.get(computer.id)
    assert {:error, "not_done", _} = act("computer_read", fields)
    assert {:ok, %{removed: true}} = act("computer_remove", Map.put(fields, "confirm", true))
    refute Computers.get(computer.id)
    assert {:ok, %{code: code}} = act("computer_add", %{"name" => "studio"})
    assert code =~ ~r/\A[A-Z2-7]{4}(-[A-Z2-7]{4}){3}\z/

    on = %{"repository" => "example/repo", "on" => true}
    assert {:error, "needs_confirm", _} = act("discord", on)
    refute Koba.Notices.Discord.on?("example/repo")
    assert {:ok, %{on: true}} = act("discord", Map.put(on, "confirm", true))
    assert {:ok, %{on: false}} = act("discord", %{on | "on" => false})
  end

  test "K84-AC7 MCP, the API, and the command do the same" do
    port = server!()
    home = Work.home()

    assert {200, list} = ask(:get, "/api/actions")
    assert Enum.map(list["actions"], & &1["name"]) == Actions.names()
    assert {:ok, %{data: mcp}} = Tools.answer(fn -> Actions.run(nil, nil) end)
    assert mcp |> Jason.encode!() |> Jason.decode!() == list

    assert {200, %{"action" => "queue_add", "added" => true}} =
             ask(:post, "/api/actions/queue_add", ticket(1))

    assert {output, "", 0} =
             koba(home, port, [
               "act",
               "queue_add",
               "example/repo#2",
               "--due",
               "week",
               "--step",
               "3"
             ])

    assert output =~ "Koba did it: queue_add"
    assert waits() == ~w(1 2)
    assert Repo.get_by(QueueLine, number: "2").options == %{"step" => "3"}

    assert {_, "", 0} = koba(home, port, ~w(act short_reviews --on true))
    assert Work.setting().short_reviews
    assert {_, "", 0} = koba(home, port, ~w(act queue_cost --dollars 7.5))
    assert Work.setting().day_cost == 7.5
    assert {text, "", 0} = koba(home, port, ["act"])
    for name <- Actions.names(), do: assert(text =~ "#{name}\n")

    assert {"", _, 2} = koba(home, port, ~w(act none))
    assert {"", text, 2} = koba(home, port, ~w(act queue_start --none 1))
    assert text =~ "queue_start"
    assert {"", _, 2} = koba(home, port, ~w(act short_reviews --on maybe))

    assert {"", text, 10} =
             koba(home, port, ["act", "queue_add", "example/repo#3", "--after", "3"])

    assert text =~ "cannot wait for itself"

    assert {400, _} = ask(:post, "/api/actions/none", %{})
    assert {405, _} = ask(:get, "/api/actions/queue_start")
    assert {404, _} = ask(:post, "/api/actions/queue_remove", ticket("9"))
  end

  test "K84-AC9 a server permits only the actions of its pages" do
    Application.put_env(:koba, :server_mode, Koba.ServerFixture.settings())
    on_exit(fn -> Application.delete_env(:koba, :server_mode) end)

    for name <- ~w(queue_start queue_pause rex_start agents_place),
        do: assert({:error, "no_work_here", _} = act(name))

    assert Work.setting().queue == "off"
    assert {:ok, _} = act("notifications_done")
  end
end
