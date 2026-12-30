defmodule Koba.RunsReviewTest do
  @moduledoc """
  The review of the runs (#152) with synthetic runs. The four patterns are the same failure in more than one
  attempt or ticket, a correction without an effect, a return that most tickets have, and the time and the
  use of each one. A run that does not start is a pattern too.
  """
  use Koba.DataCase, async: false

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

  test "only an API key shows the price of the sessions as money" do
    data = %{"cost" => 91.46, "tokens" => 1_200}
    assert RunsReview.use_text(data, "API key") == "$91.46 of sessions"
    assert RunsReview.use_text(data, "subscription") == "1200 tokens of sessions"
    assert RunsReview.use_text(data, "not known") == "1200 tokens of sessions"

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
    assert text =~ "1200 tokens of sessions"
    refute text =~ "$"
  end
end
