defmodule Koba.Delivery.CandidateOutcomeTest do
  use Koba.DataCase, async: false
  import Koba.ApiFixture, only: [run!: 3]

  alias Koba.Delivery.{Outcome, Targets}

  @first ~U[2026-01-02 10:00:00Z]
  @later ~U[2026-01-03 11:00:00Z]
  @last ~U[2026-01-04 12:00:00Z]

  setup do
    start_supervised!(Koba.Jido)
    :ok
  end

  defp policy(version, letter) do
    %{
      "repository" => "example/repo",
      "number" => "1",
      "revision" => String.duplicate(letter, 40),
      "version" => version,
      "checks" => ["verify"],
      "destinations" =>
        for {id, kind} <- [{"site", "server"}, {"shop", "store"}] do
          %{"id" => id, "kind" => kind, "required" => true, "signature" => false}
        end
    }
  end

  defp receipt(policy, id, stage, proof \\ %{}) do
    Map.merge(Map.take(policy, ~w(repository number revision version)), %{
      "id" => "#{id}-#{policy["version"]}-#{stage}",
      "destination" => id,
      "stage" => stage,
      "attempt" => 1,
      "digest" => String.duplicate(String.first(policy["revision"]), 64),
      "proof" => proof
    })
  end

  defp working(policy) do
    [
      receipt(policy, "site", "available", %{
        "checks" => %{"verify" => "passed"},
        "changelog" => "docs/changes.md",
        "demo" => "evidence/not-there.mp4"
      }),
      receipt(policy, "site", "accepted", %{
        "running_digest" => String.duplicate(String.first(policy["revision"]), 64),
        "visible_test" => %{"name" => "Open the page", "outcome" => "passed"}
      })
    ]
  end

  defp review(policy),
    do: [receipt(policy, "shop", "submitted"), receipt(policy, "shop", "in_review")]

  defp failed(policy),
    do: [receipt(policy, "site", "failed", %{"reason" => "The server did not start."})]

  defp rollback(policy),
    do: [receipt(policy, "site", "rollback", %{"reason" => "The page was empty."})]

  defp program(state, at, policy, receipts) do
    {19, "program", state,
     [
       finished_at: at,
       proof: %{
         "commit" => policy["revision"],
         "status" => if(state == "done", do: 0, else: 1),
         "delivery_policy" => policy,
         "delivery_receipts" => receipts
       }
     ]}
  end

  defp save!(programs, started_at \\ @first) do
    options = [mode: "steps", state: "stopped", started_at: started_at, finished_at: @last]
    run!(1, options, programs)
  end

  defp rows do
    targets = Outcome.for_ticket(%{repository: "example/repo", number: "1"}, []).targets
    assert is_list(targets), "targets: #{inspect(targets)}"
    Map.new(targets, &{&1["id"], &1})
  end

  test "K69-AC12 a failed program shows its candidate beside the last working report" do
    a = policy("1.0.0", "a")
    b = policy("2.0.0", "b")

    save!([
      program("done", @first, a, working(a) ++ review(a)),
      program("failed", @later, b, failed(b))
    ])

    assert %{"site" => site, "shop" => shop} = rows()
    assert %{"status" => "failed", "version" => "2.0.0", "candidate_version" => "2.0.0"} = site
    assert site["reason"] == "The server did not start."
    assert site["recorded_at"] == "2026-01-03T11:00:00Z"
    assert site["working_version"] == "1.0.0"
    assert site["working_receipt"] == "site-1.0.0-accepted"
    assert site["working_at"] == "2026-01-02T10:00:00Z"
    assert site["working_verification"] == "reported"

    assert %{"status" => "pending", "working_version" => nil, "candidate_version" => "2.0.0"} =
             shop

    assert shop["earlier_review"] == %{
             "version" => "1.0.0",
             "status" => "in_review",
             "recorded_at" => "2026-01-02T10:00:00Z"
           }

    assert {:error, :stale_policy} = Targets.for_ticket(a)
    assert Targets.for_ticket(b) == Targets.read("example/repo", 1)
  end

  test "K69-AC12 a rolled back version does not hide the version before it" do
    [a, b, c] =
      for {version, letter} <- [{"1.0.0", "a"}, {"2.0.0", "b"}, {"3.0.0", "c"}],
          do: policy(version, letter)

    save!([
      program("done", @first, a, working(a)),
      program("done", @later, b, working(b)),
      program("failed", @last, b, rollback(b))
    ])

    assert %{"site" => site} = rows()
    assert %{"status" => "rollback", "version" => "2.0.0", "working_version" => "1.0.0"} = site
    assert site["reason"] == "The page was empty."

    save!([program("done", @last, c, [])], @last)
    assert %{"site" => site} = rows()
    assert %{"status" => "pending", "working_version" => "1.0.0"} = site
  end

  test "K69-AC12 a late rollback of an old version does not replace the current candidate" do
    a = policy("1.0.0", "a")
    b = policy("2.0.0", "b")

    save!([
      program("done", @first, a, working(a)),
      program("done", @later, b, review(b)),
      program("failed", @last, a, rollback(a))
    ])

    assert %{"site" => site, "shop" => shop} = rows()
    assert %{"status" => "pending", "candidate_version" => "2.0.0"} = site
    assert site["working_version"] == nil
    assert %{"status" => "in_review", "version" => "2.0.0", "earlier_review" => nil} = shop
  end

  test "K69-AC12 a fabricated or foreign receipt never gives verified proof" do
    a = policy("1.0.0", "a")
    save!([program("done", @first, a, working(a))])
    assert %{"site" => site} = rows()
    assert site["verification"] == "reported"
    assert {:ok, %{"status" => "incomplete"}} = Targets.read("example/repo", 1)

    claim = Map.put(List.last(working(a)), "verification", "verified")
    assert {:error, :invalid_receipt} = Targets.preview(a, [hd(working(a)), claim])
    foreign = %{hd(working(a)) | "revision" => String.duplicate("f", 40)}
    assert {:error, :receipt_mismatch} = Targets.preview(a, [foreign])

    # A failed program that names another commit gives no candidate.
    b = policy("2.0.0", "b")
    {step, kind, state, fields} = program("failed", @later, b, failed(b))
    fields = put_in(fields, [:proof, "commit"], String.duplicate("e", 40))
    save!([{step, kind, state, fields}], @later)
    assert %{"site" => %{"candidate_version" => "1.0.0", "status" => "reported"}} = rows()
  end

  test "K69-AC12 a newer source without a policy is unknown and keeps the last working report" do
    a = policy("1.0.0", "a")
    {step, kind, state, fields} = program("done", @later, policy("2.0.0", "b"), [])
    fields = update_in(fields[:proof], &Map.drop(&1, ~w(delivery_policy delivery_receipts)))
    newer = {step, kind, state, fields}

    save!([program("done", @first, a, working(a) ++ review(a)), newer])
    assert {:error, :stale_policy} = Targets.read("example/repo", 1)
    assert {:error, :stale_policy} = Targets.for_ticket(a)

    assert %{"site" => site, "shop" => shop} = rows()
    assert %{"status" => "unknown", "version" => nil, "candidate_version" => nil} = site
    assert %{"verification" => "pending", "working_version" => "1.0.0"} = site
    assert %{"status" => "unknown", "working_version" => nil} = shop
    assert %{"version" => "1.0.0", "status" => "in_review"} = shop["earlier_review"]

    save!([program("failed", @last, a, rollback(a))], @later)
    assert %{"site" => %{"status" => "unknown", "working_version" => nil}} = rows()
  end
end
