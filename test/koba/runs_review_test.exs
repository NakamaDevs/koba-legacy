defmodule Koba.RunsReviewTest do
  @moduledoc """
  The review of the runs (#152) with synthetic runs. The four patterns are the same failure in more than one
  attempt or ticket, a correction without an effect, a return that most tickets have, and the time and the
  use of each one. A run that does not start is a pattern too.
  """
  use Koba.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, RunsReview}
  alias Koba.RunsReview.{Groups, Usage}
  alias Koba.Work.Run

  @start ~U[2026-01-05 10:00:00Z]

  # One attempt. `at` is in minutes after the start.
  defp row(run, position, step, kind, state, fields \\ []) do
    Map.merge(
      %{
        run: run,
        repository: "example/repo",
        number: to_string(run),
        position: position,
        step: step,
        kind: kind,
        state: state,
        message: nil,
        cost: 0.5,
        seconds: 60,
        tokens: 1_000,
        at: DateTime.add(@start, run * 60 + position, :minute)
      },
      Map.new(fields)
    )
  end

  defp kinds(groups), do: groups |> Enum.map(& &1.kind) |> Enum.sort()

  test "the same failure in two tickets is one group, with its time and its use" do
    # The numbers and the paths of a message change each time. The words stay.
    rows = [
      row(1, 1, 9, "program", "failed", message: "12 tests failed in /tmp/a/b after 300 s"),
      row(2, 1, 9, "program", "failed", message: "7 tests failed in /tmp/c/d after 41 s"),
      row(3, 1, 9, "program", "failed", message: "The compiler stopped")
    ]

    assert [group] = Groups.find(rows)
    assert group.kind == "failure"
    assert group.step == 9
    assert group.count == 2
    assert group.tickets == ["1", "2"]
    assert group.seconds == 120
    assert group.cost == 1.0
    assert group.tokens == 2_000

    # The same thing gives the same key when it comes back, so one cause has one ticket.
    later = [
      row(7, 1, 9, "program", "failed", message: "3 tests failed in /tmp/x/y after 9 s"),
      row(8, 1, 9, "program", "failed", message: "5 tests failed in /tmp/z/w after 2 s")
    ]

    assert [%{key: key}] = Groups.find(later)
    assert key == group.key
  end

  test "a correction without an effect in two tickets is one group" do
    rows =
      for run <- [1, 2] do
        [
          row(run, 1, 9, "program", "failed", message: "Failure #{run} of ticket #{run}"),
          row(run, 2, 9, "fix", "done"),
          row(run, 3, 9, "program", "failed", message: "Another text #{run} of ticket #{run}")
        ]
      end

    groups = rows |> List.flatten() |> Groups.find()
    assert [group] = Enum.filter(groups, &(&1.kind == "correction"))
    assert group.step == 9
    assert group.count == 2
    assert group.tickets == ["1", "2"]

    # A correction that helped is no group.
    helped =
      for run <- [1, 2],
          do: [row(run, 1, 9, "fix", "done"), row(run, 2, 9, "program", "done")]

    assert helped |> List.flatten() |> Groups.find() == []
  end

  test "a return that most tickets have is one group, and its time is the work that runs again" do
    rows =
      for run <- [1, 2, 3] do
        back = if run < 3, do: [row(run, 2, 7, "claude", "done", seconds: 500)], else: []
        [row(run, 1, 10, "claude", "changes_needed", seconds: 100) | back]
      end

    assert [group] = rows |> List.flatten() |> Groups.find()
    assert group.kind == "return"
    assert group.title == "Step 10 returns to step 7 in most tickets"
    assert group.count == 2
    assert group.seconds == 2 * 100 + 2 * 500

    # One ticket of four that goes back is no pattern.
    rare =
      for run <- 1..4 do
        back = if run == 1, do: [row(run, 2, 7, "claude", "done")], else: []
        [row(run, 1, 10, "claude", "done") | back]
      end

    assert rare |> List.flatten() |> Groups.find() == []
  end

  test "one look finds each pattern, the longest first, and not in the tickets that the review made" do
    failure = [
      row(1, 1, 9, "program", "failed", message: "The check failed"),
      row(2, 1, 9, "program", "failed", message: "The check failed")
    ]

    correction =
      for run <- [3, 4],
          do: [row(run, 1, 12, "fix", "failed", seconds: 900)]

    returns =
      for run <- [5, 6],
          do: [row(run, 1, 10, "claude", "done"), row(run, 2, 7, "claude", "done")]

    rows = List.flatten([failure, correction, returns])
    groups = Groups.find(rows)
    assert kinds(groups) == ["correction", "failure", "return"]
    assert hd(groups).kind == "correction"

    own = for number <- ~w(1 2 3 4), do: {"example/repo", number}
    assert kinds(Groups.find(rows, own)) == ["return"]
  end

  defp open_run(number, fields) do
    Map.merge(
      %{
        repository: "example/repo",
        number: number,
        step: 1,
        state: "starting",
        message: "The session of ticket #{number} is different",
        changed_at: DateTime.add(@start, -3600),
        queued_at: nil,
        held: nil,
        pause: nil
      },
      Map.new(fields)
    )
  end

  test "runs that do not start for 15 minutes are one group without work" do
    runs = [
      open_run("1", step: 2),
      open_run("2", []),
      # These wait for a known reason, or they changed a short time ago.
      open_run("3", queued_at: @start),
      open_run("4", held: "capacity"),
      open_run("5", pause: "paused"),
      open_run("6", changed_at: DateTime.add(@start, -14 * 60)),
      open_run("7", state: "working")
    ]

    assert [group] = Groups.waiting(runs, @start)
    assert group.kind == "waiting"
    assert group.count == 2
    assert group.tickets == ["1", "2"]
    assert group.step == 1
    assert group.seconds == 0
    assert group.cost == 0.0
    assert hd(group.texts) =~ "Ticket 1 does not start since"

    assert Groups.waiting(runs, @start, [{"example/repo", "1"}, {"example/repo", "2"}]) == []
  end

  test "a run that does not start makes the review look, also when no attempt changed" do
    now = DateTime.utc_now(:second)
    # No attempt is later than this time.
    since = DateTime.add(now, 3600)
    repository = "example/waits-#{System.unique_integer([:positive])}"

    waiting = fn ->
      case RunsReview.read(since, now) do
        {:ok, _text, %{waiting: groups}} -> Enum.filter(groups, &(&1.repository == repository))
        {:skip, "No run changed. Koba used no model"} -> []
      end
    end

    assert waiting.() == []

    Repo.insert!(%Run{
      id: Ecto.UUID.generate(),
      repository: repository,
      number: "1",
      title: "Synthetic",
      place: "rex",
      mode: "steps",
      clone: "repo",
      folder: ".",
      branch: "main",
      state: "starting",
      message: "The session is different",
      started_at: DateTime.add(now, -3600),
      changed_at: DateTime.add(now, -3600)
    })

    assert [group] = waiting.()
    assert group.count == 1
    assert group.title == "Runs do not start: The session is different"
  end

  test "the report of Claude Code gives the percentage of each limit" do
    report = %{
      "type" => "assistant",
      "usage_report" => %{
        "rate_limits" => %{
          "limits" => [
            %{
              "kind" => "weekly_all",
              "percent" => 72,
              "resets_at" => "2026-01-07T23:00:00+00:00"
            },
            %{
              "kind" => "weekly_scoped",
              "percent" => 70,
              "resets_at" => "2026-01-07T23:00:00+00:00",
              "scope" => %{"model" => %{"display_name" => "Model A"}}
            }
          ],
          "extra_usage" => %{"is_enabled" => false, "utilization" => nil}
        }
      }
    }

    assert Usage.report_of([%{"type" => "system"}, report]) == %{
             "limits" => [
               %{
                 "name" => "weekly_all",
                 "percent" => 72,
                 "resets_at" => "2026-01-07T23:00:00+00:00"
               },
               %{
                 "name" => "weekly_scoped (Model A)",
                 "percent" => 70,
                 "resets_at" => "2026-01-07T23:00:00+00:00"
               }
             ],
             "extra_use" => false
           }

    # A report without the numbers says that it does not know them.
    assert Usage.report_of([]) == %{"limits" => [], "extra_use" => "not known"}
  end

  describe "the look at the full repository (#169)" do
    import Koba.AgentFixture

    alias Koba.{Planner, Tasks}
    alias Koba.RunsReview.{Group, Simplify}

    setup do
      root = agents!()
      Koba.Work.save_setting(place: "headless")
      # Another test can leave a group, and the limit counts all tickets of the day.
      Repo.delete_all(Group)
      Tasks.put_option(RunsReview.id(), "simplified", %{})
      Tasks.put_option(RunsReview.id(), "tickets_a_day", 3)

      # A false tracker. Without a stub, a request fails the test, so no test asks the real one.
      token = System.get_env("GITHUB_TOKEN")
      System.put_env("GITHUB_TOKEN", "synthetic")
      Application.put_env(:koba, :tracker_options, plug: {Req.Test, __MODULE__})
      Req.Test.set_req_test_to_shared()

      on_exit(fn ->
        Application.delete_env(:koba, :tracker_options)

        if token,
          do: System.put_env("GITHUB_TOKEN", token),
          else: System.delete_env("GITHUB_TOKEN")
      end)

      %{root: root}
    end

    defp proposal(title, fields \\ %{}) do
      Map.merge(
        %{
          "title" => title,
          "what" => "The module lib/old.ex has no caller.",
          "same" => "No code and no test calls it.",
          "guard" => false,
          "files" => ["lib/old.ex"]
        },
        fields
      )
    end

    defp answers!(root, proposals) do
      answer = %{is_error: false, structured_output: %{proposals: proposals}, total_cost_usd: 0.1}
      File.write!(Path.join(root, "plan.json"), Jason.encode!(answer))
    end

    defp group!(key, step, fields \\ []) do
      Repo.insert!(
        struct(
          %Group{
            key: key,
            kind: "failure",
            repository: "example/repo",
            step: step,
            title: "Step #{step} fails again and again: the number of jobs is empty",
            count: 3,
            # The group with the most work is first.
            data: %{
              "tickets" => ["1", "2"],
              "seconds" => 600 - step,
              "cost" => 1.0,
              "tokens" => 1_000,
              "texts" => ["The number of jobs is empty in step #{step}"],
              "payment" => "subscription"
            },
            first_at: @start,
            last_at: @start,
            updated_at: @start
          },
          fields
        )
      )
    end

    defp judges!(root, answers) do
      groups =
        for {key, same} <- answers do
          %{
            key: key,
            cause: "repository",
            proof: "The check gets no number of jobs.",
            sure: "high",
            same_as: same
          }
        end

      answer = %{is_error: false, structured_output: %{groups: groups}, total_cost_usd: 0.1}
      File.write!(Path.join(root, "plan.json"), Jason.encode!(answer))
    end

    defp tracker!(test) do
      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:tracker, conn.request_path, Jason.decode!(body)})

        if String.ends_with?(conn.request_path, "/issues"),
          do: Req.Test.json(conn, %{number: 12, node_id: "I12", html_url: "https://t.test/12"}),
          else: Req.Test.json(conn, %{data: %{}})
      end)
    end

    test "#168 one cause in two steps makes one ticket, also when it comes back", %{root: root} do
      tracker!(self())
      first = group!("aaaa", 9)
      second = group!("bbbb", 12)

      # The judge says that the group of step 12 has the cause of the group of step 9.
      judges!(root, %{"aaaa" => "", "bbbb" => "aaaa"})
      assert {:ok, "2 of 2 groups have a cause." <> _} = RunsReview.judge([first, second], nil)
      assert File.read!(Path.join(root, "plan.args")) =~ "same_as"
      assert %{cause_key: nil} = Repo.get!(Group, "aaaa")
      assert %{cause_key: "aaaa"} = Repo.get!(Group, "bbbb")

      assert {:ok, "1 new ticket"} = RunsReview.tickets()
      assert [%{state: "ticket"}, %{state: "ticket"}] = Repo.all(Group)
      assert RunsReview.made_today() == 1
      assert Repo.get!(Group, "bbbb").note =~ "The cause is the same as for step 9. Ticket 12"

      assert_received {:tracker, "/repos/example/repo/issues", %{"body" => body}}
      refute_received {:tracker, "/repos/example/repo/issues", _}
      assert body =~ "The cause is in the steps 9, 12."
      assert body =~ "Also step 12: 3 times in 2 tickets"
      assert %{items: [%{number: "12"}]} = Planner.Source.plan("runs:aaaa")
      assert Planner.Source.plan("runs:bbbb") == nil

      # A third step with the same cause in a later look gets the open ticket, and Koba writes it there.
      third = group!("cccc", 14)
      judges!(root, %{"cccc" => "bbbb"})
      assert {:ok, _} = RunsReview.judge([third], nil)
      assert File.read!(Path.join(root, "plan.prompt")) =~ "<known>"
      assert %{cause_key: "aaaa"} = Repo.get!(Group, "cccc")
      assert {:ok, "0 new tickets"} = RunsReview.tickets()
      assert %{state: "ticket", note: note} = Repo.get!(Group, "cccc")
      assert note =~ "Ticket 12 corrects the same cause, so Koba made no second ticket."

      assert_received {:tracker, "/repos/example/repo/issues/12/comments",
                       %{"body" => "The review of the runs found the same cause" <> _}}

      # The run of the ticket is done, and then the cause comes back in one more step: no second ticket.
      done = ~U[2026-01-06 10:00:00Z]

      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "12",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".",
        branch: "main",
        state: "done",
        started_at: @start,
        changed_at: done,
        finished_at: done
      })

      group!("dddd", 16, cause: "repository", cause_key: "aaaa", last_at: DateTime.add(done, 60))
      assert {:ok, "0 new tickets"} = RunsReview.tickets()
      assert %{state: "came_back", note: note} = Repo.get!(Group, "dddd")
      assert note =~ "This cause came back after the correction of ticket 12."
      refute_received {:tracker, "/repos/example/repo/issues" <> _, _}
      assert RunsReview.made_today() == 1

      # The page has the same ticket for each group of the cause.
      for %{ticket: ticket} <- RunsReview.view().groups, do: assert(ticket.number == "12")
    end

    test "#168 a cause that makes the active run wrong holds it between two steps until the correction",
         %{root: root} do
      alias Koba.RunsReview.Hold
      alias Koba.Work.{Queue, Stalls}

      tracker!(self())
      first = group!("aaaa", 9)
      second = group!("bbbb", 12, repository: "example/other")

      run = fn number, fields ->
        Repo.insert!(
          struct(
            %Run{
              id: Ecto.UUID.generate(),
              repository: "example/repo",
              number: number,
              title: "Synthetic",
              place: "headless",
              mode: "steps",
              clone: "repo",
              folder: ".",
              branch: "main",
              state: "working",
              step: 6,
              started_at: @start,
              changed_at: @start
            },
            fields
          )
        )
      end

      active = run.("1", [])

      # Without the word of the judge, nothing holds: the default is no hold.
      judges!(root, %{"aaaa" => "", "bbbb" => ""})
      assert {:ok, _} = RunsReview.judge([first, second], nil)
      assert File.read!(Path.join(root, "plan.args")) =~ "holds_runs"
      assert %{hold: false} = Repo.get!(Group, "aaaa")

      # The judge says that the cause of step 9 makes the active runs wrong.
      Repo.update_all(Group, set: [cause: nil])
      answer = Jason.decode!(File.read!(Path.join(root, "plan.json")))

      groups =
        for group <- answer["structured_output"]["groups"],
            do: Map.put(group, "holds_runs", group["key"] == "aaaa")

      File.write!(
        Path.join(root, "plan.json"),
        Jason.encode!(put_in(answer, ["structured_output", "groups"], groups))
      )

      assert {:ok, _} = RunsReview.judge([first, second], nil)
      assert %{hold: true} = Repo.get!(Group, "aaaa")
      assert %{hold: false} = Repo.get!(Group, "bbbb")

      # No ticket yet, so nothing holds.
      assert Queue.hold(active, 7, [], "program") == nil

      Tasks.put_option(RunsReview.id(), "tickets_a_day", 1)
      assert {:ok, "1 new ticket"} = RunsReview.tickets()
      assert %{state: "ticket", note: note} = Repo.get!(Group, "aaaa")
      assert note =~ "Ticket 12 is in the first place of the queue."
      assert note =~ "Koba holds the runs of example/repo between two steps"

      # The next step of the active run does not start. The text says why, and for which ticket.
      assert {:correction, %{repository: "example/repo", number: "12"}, title} =
               reason = Queue.hold(active, 7, [], "program")

      assert Queue.held(reason) == "correction"
      text = Queue.step_text(7, reason)
      assert text =~ "Step 7 waits for the correction of ticket 12 of example/repo."
      assert text =~ title

      # A run of another repository, the run of the correction, and a run that integrates do not wait.
      assert Queue.hold(run.("3", repository: "example/else"), 7, [], "program") == nil
      correction = run.("12", [])
      assert Queue.hold(correction, 7, [], "program") == nil
      assert Queue.hold(active, 12, [], "program") == nil
      assert Queue.hold(active, 16, [], "program") == nil

      # The run on hold is in the queue of the steps. It is no stall, and no run that does not start.
      later = run.("2", [])

      for held <- [active, later] do
        Koba.Work.update(held,
          state: "starting",
          step: 7,
          held: "correction",
          queued_at: DateTime.utc_now(),
          message: text
        )
      end

      active = Koba.Work.get(active.id)
      assert Queue.ready() == []
      assert Stalls.list(repository: "example/repo") == []
      assert Koba.Work.not_started_since(active, DateTime.add(DateTime.utc_now(), 3_600)) == nil

      # The owner continues one run. The other one still waits.
      assert {:error, "This run does not wait for a correction."} = Hold.continue(correction)
      assert {:ok, _} = Hold.continue(active)
      assert Queue.ready() == [active.id]
      assert %{continued: [id]} = Repo.get!(Group, "aaaa")
      assert id == active.id

      # The correction is done, so the other run continues by itself.
      Koba.Work.update(correction, state: "done", finished_at: DateTime.utc_now(:second))
      assert Queue.hold(Koba.Work.get(later.id), 7, [], "program") == nil
      assert later.id in Queue.ready()
    end

    test "#168 a draft from before the correction loses its price in dollars when a subscription pays" do
      Repo.delete_all(RunsReview.Group)
      data = %{"cost" => 8.52, "tokens" => 4_300, "tickets" => ["1", "2"], "seconds" => 2_432}

      group =
        Repo.insert!(%RunsReview.Group{
          key: "old1",
          kind: "correction",
          repository: "example/repo",
          step: 9,
          title: "The corrections of step 9 do not help",
          count: 9,
          cause: "repository",
          sure: "high",
          proof: "The check fails.",
          first_at: @start,
          last_at: @start,
          updated_at: @start,
          # The look that made the draft did not know what pays.
          data: data
        })

      old =
        "Before the correction: 9 times in 2 tickets, 2432 seconds of work, $8.52 of sessions, in the last 14 days."

      source = %{
        RunsReview.source(group, "example/repo")
        | text: "Cause: repository (high). " <> old
      }

      assert {:ok, plan, :new} = Koba.Planner.Source.draft(source)
      assert [%{state: "draft", spec: spec} = item] = plan.items
      assert spec =~ "$8.52 of sessions"

      # The next look knows that a subscription pays.
      group
      |> Ecto.Changeset.change(data: Map.put(data, "payment", "subscription"))
      |> Repo.update!()

      assert RunsReview.refresh_drafts() == :ok
      spec = Repo.get!(Koba.Planner.Item, item.id).spec

      assert spec =~
               "2432 seconds of work, the sessions used 4300 tokens, a subscription pays, in the last 14 days."

      refute spec =~ "$"

      # A draft that is a ticket keeps its text.
      Repo.update_all(Koba.Planner.Item, set: [state: "todo", number: "7", spec: old])
      assert RunsReview.refresh_drafts() == :ok
      assert Repo.get!(Koba.Planner.Item, item.id).spec == old
    end

    test "#168 above the weekly limit of the subscription, the review uses no model", %{
      root: root
    } do
      usage = %{
        "limits" => [
          %{"name" => "weekly_all", "percent" => 80},
          %{"name" => "weekly_scoped (Model A)", "percent" => 92},
          # A limit of some hours is not the weekly limit.
          %{"name" => "session", "percent" => 99},
          %{"name" => "weekly_other", "percent" => "not known"}
        ]
      }

      assert RunsReview.weekly() == 90
      assert RunsReview.weekly_now(usage) == 92
      assert RunsReview.weekly_now(%{}) == nil
      # Without a percentage, Koba does not know the limit, so the review works.
      assert RunsReview.stop_text(%{}) == nil

      stop = RunsReview.stop_text(usage)
      assert stop =~ "is at 92 percent, and the review stops above 90 percent. Koba used no model"

      group = group!("aaaa", 9)
      judges!(root, %{"aaaa" => ""})
      assert {:skip, ^stop} = RunsReview.judge([group], "subscription", stop)
      refute File.exists?(Path.join(root, "plan.args"))
      assert %{cause: nil} = Repo.get!(Group, "aaaa")

      assert RunsReview.set_weekly(0) ==
               {:error, "The weekly limit is a percentage from 1 to 100"}

      assert :ok = RunsReview.set_weekly(95)
      assert RunsReview.stop_text(usage) == nil
      assert {:ok, _} = RunsReview.judge([group], "subscription", RunsReview.stop_text(usage))
      Tasks.put_option(RunsReview.id(), "weekly_percent", 90)
    end

    test "K88-AC10 a session that can only read files proposes at most 3, and a look is not due again",
         %{
           root: root
         } do
      answers!(root, for(n <- 1..5, do: proposal("Remove the old module #{n}")))
      now = DateTime.utc_now(:second)

      assert {:ok, "3 proposals for example/repo. 0 of them" <> _} = Simplify.look(now)
      groups = Repo.all(Group)
      assert length(groups) == 3
      assert Enum.all?(groups, &(&1.kind == "simplification" and &1.state == "found"))

      # The session reads the repository, and it has no tool that writes or runs.
      args = File.read!(Path.join(root, "plan.args"))
      assert args =~ "--tools\nRead,Glob,Grep\n"
      assert args =~ "--safe-mode"

      assert args =~
               "Do not propose a change to permissions, to secrets, or to the removal of data."

      # A proposal that waits, and a look of this week, start no model.
      File.rm!(Path.join(root, "plan.args"))
      assert {:skip, _} = Simplify.look(now)
      Repo.delete_all(Group)
      assert {:skip, "The last look" <> _} = Simplify.look(DateTime.add(now, 6, :day))
      refute File.exists?(Path.join(root, "plan.args"))

      # After 7 days, the same proposal has the same key, so it has one group and one ticket.
      assert {:ok, _} = Simplify.look(DateTime.add(now, 7, :day))
      assert File.exists?(Path.join(root, "plan.args"))
      assert length(Repo.all(Group)) == 3
    end

    test "K88-AC11 a proposal gets its ticket as each other group, in the limit of one day", %{
      root: root
    } do
      answers!(root, [proposal("Remove the old module"), proposal("Remove the second parser")])
      Tasks.put_option(RunsReview.id(), "tickets_a_day", 0)
      assert {:ok, _} = Simplify.look()

      # The limit of the day is used. No draft and no request to the tracker.
      assert {:ok, "0 new tickets"} = RunsReview.tickets()
      assert [%{state: "limit"}, %{state: "limit"}] = Repo.all(Group)
      assert Planner.Source.plans(for g <- Repo.all(Group), do: "runs:" <> g.key) == %{}

      test = self()

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:tracker, conn.request_path, Jason.decode!(body)})

        if String.ends_with?(conn.request_path, "/issues"),
          do: Req.Test.json(conn, %{number: 12, node_id: "I12", html_url: "https://t.test/12"}),
          else: Req.Test.json(conn, %{data: %{}})
      end)

      Tasks.put_option(RunsReview.id(), "tickets_a_day", 1)
      assert {:ok, "1 new ticket"} = RunsReview.tickets()
      assert [made] = Repo.all(from g in Group, where: g.state == "ticket")
      assert [%{state: "limit"}] = Repo.all(from g in Group, where: g.state != "ticket")

      assert_received {:tracker, "/repos/example/repo/issues",
                       %{"title" => title, "body" => body}}

      assert title == made.title
      assert body =~ "The module lib/old.ex has no caller."
      assert body =~ "No code and no test calls it."

      # The ticket is in the backlog, and it does not go before the other work.
      assert made.note =~ "Ticket 12 proposes it. It is in the backlog"

      assert %{items: [%{state: "backlog", number: "12"}]} =
               Planner.Source.plan("runs:" <> made.key)

      assert Koba.Work.Queue.waiting() == %{}
    end

    test "K88-AC12 a proposal that changes a check of permissions, secrets or data gets no ticket",
         %{
           root: root
         } do
      answers!(root, [
        proposal("Remove the second check of the role", %{"guard" => true}),
        # The model did not say it, but the words say it.
        proposal("Remove the test of the token", %{
          "what" => "test/token_test.exs repeats a test."
        }),
        proposal("Remove the copy before a removal", %{"files" => ["lib/backup.ex"]}),
        # An answer without the reason is no proposal.
        proposal("Remove a text", %{"same" => " "})
      ])

      assert {:ok, "3 proposals for example/repo. 3 of them change a check" <> _} =
               Simplify.look()

      assert {:ok, "0 new tickets"} = RunsReview.tickets()

      groups = Repo.all(Group)
      assert length(groups) == 3

      for group <- groups do
        assert group.state == "owner"
        assert group.note =~ "Only you can decide it."
        assert Planner.Source.plan("runs:" <> group.key) == nil
      end
    end
  end

  test "only an API key shows the price of the sessions as money" do
    data = %{"cost" => 91.46, "tokens" => 1_200}
    # The one text function of each page says it (#168).
    assert RunsReview.use_text(data, "API key") == "the sessions used $91.46, an API key pays"

    assert RunsReview.use_text(data, "subscription") ==
             "the sessions used 1200 tokens, a subscription pays"

    assert RunsReview.use_text(data, "not known") ==
             "the sessions used $91.46 at API prices, what pays: not known"

    # A number for a program has only the dollars that an API key pays.
    assert Usage.dollars([{"API key", 1.5, 10}, {"subscription", 26.47, 1_200}]) == 1.5
    assert Usage.dollars([{"subscription", 26.47, 1_200}]) == nil
    assert Usage.dollars([{nil, 26.47, nil}], "subscription") == nil

    group = %RunsReview.Group{
      key: "k",
      kind: "failure",
      repository: "example/repo",
      step: 9,
      title: "Step 9 fails again and again",
      count: 2,
      cause: "repository",
      sure: "high",
      proof: "The check fails.",
      last_at: @start,
      data: Map.merge(data, %{"tickets" => ["1"], "seconds" => 60, "payment" => "subscription"})
    }

    text = RunsReview.source(group, "example/repo").text
    assert text =~ "the sessions used 1200 tokens, a subscription pays, in the last"
    refute text =~ "$"
  end

  test "#168 one function says the use: tokens for a subscription, and money only for an API key" do
    assert Usage.cost_text([{"subscription", 26.47, 1_200}]) == "1200 tokens, a subscription pays"

    assert Usage.cost_text([{"subscription", 0.02, nil}]) ==
             "tokens not known, a subscription pays"

    assert Usage.cost_text([{"API key", 1.5, 900}]) == "$1.50, an API key pays"
    assert Usage.cost_text([{nil, 26.47, 1_200}]) == "$26.47 at API prices, what pays: not known"
    assert Usage.cost_text([{"not known", 0.0, 0}]) == "cost not known, what pays: not known"
    assert Usage.cost_text([]) == "no model"

    # Each payment keeps its own sum, so the dollars of a subscription never show.
    parts = [{"subscription", 3.0, 500}, {"subscription", 2.0, 700}, {"API key", 0.25, 10}]
    assert Usage.cost_text(parts) == "1200 tokens, a subscription pays + $0.25, an API key pays"

    # A program has no session.
    tries = [
      %{kind: "claude", payment: "subscription", cost: 1.0, tokens_in: 100, tokens_out: 20},
      %{kind: "program", payment: nil, cost: 0.0, tokens_in: nil, tokens_out: nil}
    ]

    assert Usage.parts(tries) == [{"subscription", 1.0, 120}]
  end

  test "#168 a sum without a record of its payment shows no money when a subscription pays for the account" do
    part = [{nil, 26.47, 1_200}]
    assert Usage.cost_text(part, "subscription") == "1200 tokens, a subscription pays"
    assert Usage.cost_text(part, "API key") == "$26.47 at API prices, what pays: not known"
    assert Usage.each([{nil, 3.0, 500}, {nil, 1.0, 700}], 2) == [{nil, 2.0, 600}]

    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "1",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".",
        branch: "main",
        state: "ended",
        started_at: now,
        changed_at: now,
        finished_at: now
      })

    # A try from before Koba recorded what pays.
    Repo.insert!(%Koba.Work.Attempt{
      run_id: run.id,
      position: 1,
      step: 20,
      attempt: 1,
      kind: "claude",
      state: "done",
      model: "claude-opus-4-8",
      cost: 4.0,
      tokens_in: 900,
      tokens_out: 100,
      started_at: now,
      finished_at: now
    })

    texts = fn ->
      metrics = Koba.Work.Metrics.read(DateTime.add(now, 60)).now
      row = Enum.find(Koba.Work.Models.report(), &(&1.key == "20"))

      [
        Koba.Work.Queue.use_text(),
        metrics.use,
        metrics.use_each,
        row.use,
        row.use_of_a_try,
        Usage.run_text(run)
      ]
    end

    for text <- texts.(), do: assert(text == "$4.00 at API prices, what pays: not known")

    # The last look of the review says that a subscription pays for the account.
    look = Koba.Tasks.open(RunsReview.id(), "schedule")
    Koba.Tasks.Program.keep(look, %{"usage" => %{"payment" => "subscription"}})

    for text <- texts.(), do: assert(text == "1000 tokens, a subscription pays")
  end

  test "#168 a run that does not start for 15 minutes starts a look, and the queue says that it waits" do
    now = ~U[2026-01-05 12:00:00Z]
    last_end = DateTime.add(now, -10, :minute)
    refute RunsReview.early?(now, last_end)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "1",
        title: "Synthetic",
        place: "rex",
        mode: "steps",
        clone: "repo",
        folder: ".",
        branch: "main",
        state: "starting",
        message: "The session is different",
        started_at: DateTime.add(now, -16, :minute),
        changed_at: DateTime.add(now, -16, :minute)
      })

    # At 14 minutes it is too early. At 16 minutes the look starts, and only one time.
    refute RunsReview.early?(DateTime.add(now, -2, :minute), last_end)
    assert RunsReview.early?(now, last_end)
    refute RunsReview.early?(now, now)

    task = Enum.find(Koba.Tasks.programs(), &(&1["id"] == RunsReview.id()))
    done = Koba.Tasks.open(RunsReview.id(), "schedule")
    Koba.Tasks.close(done.id, "done")

    Repo.update_all(from(r in Koba.Tasks.Run, where: r.id == ^done.id),
      set: [finished_at: last_end]
    )

    assert Koba.Tasks.interval_due?(task, now)
    refute Koba.Tasks.interval_due?(task, DateTime.add(now, -2, :minute))

    # The queue does not say that this ticket works.
    line = %Koba.Work.QueueLine{kind: "ticket", repository: "example/repo", number: "1"}
    text = Koba.Work.Queue.work_text(line, run)
    assert text =~ ~r/\AWaits since \d{4}-\d\d-\d\d \d\d:\d\d UTC: the run does not start\./
    assert Koba.Work.not_started_since(%{run | queued_at: now}) == nil

    assert Koba.Work.Queue.work_text(line, %{run | state: "working"}) ==
             "The session is different"
  end
end
