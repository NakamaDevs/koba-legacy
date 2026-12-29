defmodule Koba.Delivery.TargetsTest do
  use Koba.DataCase, async: false

  defp run!(number, options, attempts) do
    attempts =
      Enum.map(attempts, fn {step, kind, state, fields} ->
        {step, kind, state, Keyword.put_new(fields, :finished_at, DateTime.utc_now(:second))}
      end)

    Koba.ApiFixture.run!(number, options, attempts)
  end

  alias Koba.Delivery.Targets

  @revision String.duplicate("a", 40)
  @digest String.duplicate("b", 64)

  defp destination(id, kind) do
    %{"id" => id, "kind" => kind, "required" => true, "signature" => false}
  end

  defp policy(destinations) do
    %{
      "repository" => "example/repo",
      "number" => "1",
      "revision" => @revision,
      "version" => "1.0.0",
      "checks" => ["verify"],
      "destinations" => destinations
    }
  end

  defp receipt(id, stage, proof \\ %{}, attempt \\ 1) do
    %{
      "id" => "#{id}-#{attempt}-#{stage}",
      "destination" => id,
      "stage" => stage,
      "attempt" => attempt,
      "repository" => "example/repo",
      "number" => "1",
      "revision" => @revision,
      "version" => "1.0.0",
      "digest" => @digest,
      "proof" => proof
    }
  end

  defp common do
    %{
      "checks" => %{"verify" => "passed"},
      "changelog" => "docs/changes.md",
      "demo" => "evidence/demo.mp4"
    }
  end

  defp live do
    %{
      "running_digest" => @digest,
      "visible_test" => %{"name" => "Open the page", "outcome" => "passed"}
    }
  end

  defp install do
    %{
      "installation" => %{
        "clean" => true,
        "digest" => @digest,
        "version" => "1.0.0",
        "environment" => "Test computer",
        "outcome" => "passed"
      }
    }
  end

  defp target(snapshot, id), do: Enum.find(snapshot["destinations"], &(&1["id"] == id))

  test "K69-AC2 a failed candidate and a store in review keep their last working reports" do
    previous = policy([destination("site", "server"), destination("store", "store")])
    current = %{previous | "revision" => String.duplicate("c", 40), "version" => "2.0.0"}

    first = [
      receipt("site", "available", common()),
      receipt("site", "accepted", live()),
      receipt("store", "submitted", common()),
      receipt("store", "approved"),
      receipt("store", "available"),
      receipt("store", "accepted", install())
    ]

    second =
      for event <- [
            receipt("site", "failed", %{"reason" => "The server did not start."}),
            receipt("store", "submitted", common()),
            receipt("store", "in_review")
          ] do
        Map.merge(event, %{
          "revision" => current["revision"],
          "version" => current["version"],
          "id" => "new-" <> event["id"],
          "digest" => String.duplicate("d", 64)
        })
      end

    rows =
      for {config, events} <- [{previous, first}, {current, second}] do
        %{
          state: "done",
          old: false,
          finished_at: DateTime.utc_now(),
          status: 0,
          revision: config["revision"],
          policy: config,
          receipts: events
        }
      end

    assert {:ok, snapshot} = Targets.project(current, rows)
    assert snapshot["status"] == "incomplete"
    assert [site, store] = snapshot["destinations"]
    assert site["status"] == "failed"
    assert store["status"] == "in_review"

    for row <- [site, store] do
      assert row["version"] == "2.0.0"
      assert row["published_version"] == nil
      assert row["working_version"] == "1.0.0"
      assert row["working_verification"] == "reported"
      assert row["verification"] == "pending"
      assert row["digest"] == String.duplicate("d", 64)
    end

    rollback = receipt("site", "rollback", %{"reason" => "The server stopped."})
    later = %{hd(rows) | state: "failed", status: 1, policy: nil, receipts: [rollback, rollback]}
    assert {:ok, revoked} = Targets.project(current, rows ++ [later])
    assert target(revoked, "site")["working_version"] == nil
    assert target(revoked, "store")["working_version"] == "1.0.0"

    duplicate = %{hd(rows) | policy: nil, old: true, receipts: first}
    assert {:ok, ^snapshot} = Targets.project(current, [duplicate | rows])
  end

  test "K69-AC6 a later rollback invalidates a confirmation and repeated receipts have one effect" do
    config = policy([destination("site", "server")])
    available = receipt("site", "available", common())
    accepted = receipt("site", "accepted", live())

    rollback =
      receipt("site", "rollback", %{"reason" => "The service returned to the old version."})

    events = [available, accepted]

    assert {:ok, report} = Targets.preview(config, events)
    assert target(report, "site")["verification"] == "reported"
    assert {:ok, confirmed} = Targets.synthetic(config, events, [accepted])
    assert target(confirmed, "site")["verification"] == "synthetic"
    assert target(confirmed, "site")["working_version"] == "1.0.0"
    assert confirmed["source"] == "synthetic"

    later = events ++ [rollback, accepted, rollback]
    assert {:ok, result} = Targets.preview(config, later)

    assert %{
             "status" => "rollback",
             "verification" => "revoked",
             "working_version" => nil,
             "timeline" => [^available, ^accepted, ^rollback]
           } = target(result, "site")

    assert {:error, :stale_confirmation} = Targets.synthetic(config, later, [accepted])
    assert {:error, :stale_confirmation} = Targets.synthetic(config, events, [available])

    assert {:error, :duplicate_confirmation} =
             Targets.synthetic(config, events, [accepted, accepted])

    retry = [receipt("site", "available", common(), 2), receipt("site", "accepted", live(), 2)]
    assert {:error, :stale_confirmation} = Targets.synthetic(config, later ++ retry, [accepted])

    assert {:error, :invalid_transition} =
             Targets.preview(config, later ++ [%{accepted | "id" => "late-acceptance"}])

    assert {:error, :receipt_conflict} =
             Targets.preview(
               config,
               later ++ [put_in(accepted, ["proof", "demo"], "docs/new.md")]
             )
  end

  test "K69-AC1 an excluded destination needs a reason and never counts as accepted" do
    excluded = %{destination("mobile", "apk") | "required" => false}
    assert {:error, :invalid_policy} = Targets.preview(policy([excluded]), [])
    excluded = Map.put(excluded, "reason", "The repository has no mobile app.")
    config = policy([destination("site", "server"), excluded])
    assert {:ok, snapshot} = Targets.preview(config, [])
    assert target(snapshot, "mobile")["status"] == "excluded"
    assert target(snapshot, "mobile")["reason"] == excluded["reason"]
    assert target(snapshot, "site")["status"] == "pending"
    assert snapshot["status"] == "incomplete"
    assert {:error, :invalid_policy} = Targets.preview(policy([excluded]), [])
  end

  test "K69-AC2 a server, a store and a failed package have independent states" do
    snapshot = Targets.demo()
    assert snapshot["status"] == "incomplete"
    assert Enum.map(snapshot["destinations"], & &1["status"]) == ~w(accepted in_review failed)
    assert [false, false, true] == Enum.map(snapshot["destinations"], & &1["retry"])
    assert ["1.0.0", nil, nil] == Enum.map(snapshot["destinations"], & &1["published_version"])
    assert Enum.all?(snapshot["destinations"], &(&1["revision"] == snapshot["revision"]))
  end

  test "K69-AC3 a store approval and availability do not prove acceptance" do
    config = policy([destination("store", "store")])

    receipts =
      for stage <- ~w(submitted in_review approved available),
          do: receipt("store", stage, common())

    for count <- 1..length(receipts) do
      assert {:ok, snapshot} = Targets.preview(config, Enum.take(receipts, count))
      assert snapshot["status"] == "incomplete"
      assert target(snapshot, "store")["status"] == Enum.at(receipts, count - 1)["stage"]
    end

    accepted = receipt("store", "accepted", install())
    assert {:ok, complete} = Targets.preview(config, receipts ++ [accepted, accepted])
    assert complete["status"] == "incomplete"
    assert target(complete, "store")["status"] == "reported"
    assert length(target(complete, "store")["timeline"]) == 5
    assert {:error, :invalid_transition} = Targets.preview(config, [accepted])

    assert {:error, :receipt_conflict} =
             Targets.preview(
               config,
               receipts ++ [accepted, %{accepted | "digest" => String.duplicate("f", 64)}]
             )
  end

  test "K69-AC4 checks, release notes, a demo and a required signature belong to the exact revision" do
    config = policy([%{destination("brew", "homebrew") | "signature" => true}])
    proof = Map.put(common(), "signature", String.duplicate("c", 64))
    accepted = receipt("brew", "accepted", install())

    for missing <- ~w(checks changelog demo signature) do
      available = receipt("brew", "available", Map.delete(proof, missing))
      assert {:ok, pending} = Targets.preview(config, [available, accepted])
      assert pending["status"] == "incomplete"
      assert missing in target(pending, "brew")["missing"]
    end

    available = receipt("brew", "available", proof)

    assert {:ok, %{"status" => "incomplete"} = reported} =
             Targets.preview(config, [available, accepted])

    assert target(reported, "brew")["status"] == "reported"

    assert {:error, :receipt_mismatch} =
             Targets.preview(config, [available, %{accepted | "version" => "1.0.1"}])

    assert {:error, :receipt_mismatch} =
             Targets.preview(config, [
               available,
               %{accepted | "digest" => String.duplicate("c", 64)}
             ])

    assert {:error, :receipt_mismatch} =
             Targets.preview(config, [
               available,
               %{accepted | "revision" => String.duplicate("c", 40)}
             ])
  end

  test "K69-AC5 a server and a clean install must match the published digest" do
    for {kind, proof, changed} <- [
          {"server", live(), %{live() | "running_digest" => String.duplicate("d", 64)}},
          {"server", live(), Map.delete(live(), "visible_test")},
          {"hex", install(), put_in(install(), ["installation", "clean"], false)},
          {"mix", install(),
           put_in(install(), ["installation", "digest"], String.duplicate("e", 64))},
          {"alfred", install(), put_in(install(), ["installation", "version"], "1.0.1")}
        ] do
      config = policy([destination("app", kind)])
      available = receipt("app", "available", common())

      assert {:ok, %{"status" => "incomplete"} = reported} =
               Targets.preview(config, [available, receipt("app", "accepted", proof)])

      assert target(reported, "app")["status"] == "reported"

      assert {:ok, %{"status" => "incomplete"}} =
               Targets.preview(config, [available, receipt("app", "accepted", changed)])
    end
  end

  test "K69-AC6 only the failed destination can retry and a rollback keeps the history" do
    config = policy([destination("site", "server"), destination("brew", "homebrew")])
    site = [receipt("site", "available", common()), receipt("site", "accepted", live())]
    failure = receipt("brew", "failed", %{"reason" => "The package did not install."})
    assert {:ok, before} = Targets.preview(config, site ++ [failure])
    assert target(before, "brew")["retry"]

    assert {:error, :invalid_transition} =
             Targets.preview(config, site ++ [receipt("site", "available", common(), 2)])

    retry = [receipt("brew", "available", common(), 2), receipt("brew", "accepted", install(), 2)]
    assert {:ok, after_retry} = Targets.preview(config, site ++ [failure] ++ retry)
    assert after_retry["status"] == "incomplete"
    assert target(after_retry, "brew")["status"] == "reported"
    assert target(before, "site") == target(after_retry, "site")
    assert length(target(after_retry, "brew")["timeline"]) == 3

    rollback =
      receipt("site", "rollback", %{"reason" => "The service returned to the old version."})

    assert {:ok, rolled_back} = Targets.preview(config, site ++ [failure] ++ retry ++ [rollback])
    assert rolled_back["status"] == "incomplete"
    assert target(rolled_back, "site")["status"] == "rollback"
    assert target(rolled_back, "site")["retry"]
  end

  test "K69-AC6 a rejected store keeps both attempts and cannot borrow the old evidence" do
    config = policy([destination("store", "store")])

    old = [
      receipt("store", "submitted", common()),
      receipt("store", "in_review"),
      receipt("store", "rejected", %{"reason" => "The store requires a correction."})
    ]

    assert {:ok, rejected} = Targets.preview(config, old)
    assert target(rejected, "store")["retry"]
    assert target(rejected, "store")["status"] == "rejected"

    new = [
      receipt("store", "submitted", %{}, 2),
      receipt("store", "approved", %{}, 2),
      receipt("store", "available", %{}, 2),
      receipt("store", "accepted", install(), 2)
    ]

    assert {:ok, updated} = Targets.preview(config, old ++ new)
    assert updated["status"] == "incomplete"
    assert target(updated, "store")["missing"] == ~w(checks changelog demo)
    assert length(target(updated, "store")["timeline"]) == 7

    assert {:error, :invalid_transition} =
             Targets.preview(config, old ++ [receipt("store", "submitted", %{}, 3)])
  end

  test "K69-AC7 each supported kind has a policy and unknown or duplicate destinations fail" do
    kinds =
      ~w(server archive container homebrew hex mix alfred apk aab ios macos windows linux store package desktop_workflow)

    destinations = for kind <- kinds, do: destination(kind, kind)
    assert {:ok, snapshot} = Targets.preview(policy(destinations), [])
    assert Enum.map(snapshot["destinations"], & &1["kind"]) == kinds

    assert {:error, :invalid_policy} =
             Targets.preview(policy([destination("app", "unknown")]), [])

    assert {:error, :invalid_policy} =
             Targets.preview(policy(destinations ++ [hd(destinations)]), [])

    assert {:error, :invalid_receipt} =
             Targets.preview(policy(destinations), [receipt("server", "publish")])
  end

  test "K69-AC8 read a typed policy only from this ticket and the latest source" do
    {config, receipts} = Targets.demo_inputs("example/repo", 1)
    assert config["number"] == "1"
    assert {:error, :not_found} = Targets.read("example/repo", 1)

    proof = %{
      "commit" => config["revision"],
      "status" => 0,
      "delivery_policy" => config,
      "delivery_receipts" => receipts
    }

    run!(2, [mode: "steps"], [{19, "program", "done", [proof: proof]}])
    assert {:error, :not_found} = Targets.read("example/repo", 1)

    run!(1, [mode: "steps"], [
      {16, "program", "done", [proof: proof]},
      {17, "program", "failed", [proof: Map.put(proof, "delivery_policy", %{})]},
      {19, "program", "working", [proof: Map.put(proof, "delivery_policy", %{})]}
    ])

    assert {:ok, snapshot} = Targets.read("example/repo", 1)
    assert snapshot["source"] == "reported"
    assert target(snapshot, "server")["status"] == "reported"
  end

  test "K69-AC8 reject a stale, foreign or malformed policy" do
    {config, _} = Targets.demo_inputs("example/repo", 1)
    proof = %{"commit" => config["revision"], "status" => 0, "delivery_policy" => config}

    run!(1, [mode: "steps"], [
      {16, "program", "done", [proof: proof]},
      {19, "program", "done", [proof: %{"commit" => String.duplicate("c", 40), "status" => 0}]}
    ])

    assert {:error, :stale_policy} = Targets.read("example/repo", "1")
    assert {:error, :stale_policy} = Targets.for_ticket(config)
    foreign = %{config | "number" => "3"}

    run!(2, [mode: "steps"], [
      {19, "program", "done", [proof: %{proof | "delivery_policy" => foreign}]}
    ])

    assert {:error, :policy_mismatch} = Targets.read("example/repo", "2")

    run!(3, [mode: "steps"], [
      {19, "program", "done", [proof: %{proof | "delivery_policy" => %{}}]}
    ])

    assert {:error, :invalid_policy} = Targets.read("example/repo", "3")
  end

  test "K69-AC8 unfinished programs and replaced rollbacks cannot change the current result" do
    config = policy([destination("site", "server")])
    receipts = [receipt("site", "available", common()), receipt("site", "accepted", live())]

    proof = %{
      "commit" => @revision,
      "status" => 0,
      "delivery_policy" => config,
      "delivery_receipts" => receipts
    }

    run!(1, [mode: "steps", state: "stopped", finished_at: DateTime.utc_now(:second)], [
      {19, "program", "done", [proof: proof, finished_at: nil]}
    ])

    assert {:error, :not_found} = Targets.read("example/repo", 1)
    assert {:ok, pending} = Targets.for_ticket(config)
    assert target(pending, "site")["status"] == "pending"

    rollback = receipt("site", "rollback", %{"reason" => "The old attempt rolled back."})
    old = %{proof | "delivery_receipts" => [rollback], "status" => 1}

    run!(1, [mode: "steps"], [
      {19, "program", "done", [proof: proof]},
      {19, "program", "failed", [proof: old, old: true]}
    ])

    assert {:ok, current} = Targets.read("example/repo", 1)
    assert target(current, "site")["status"] == "reported"

    assert [
             %{"stage" => "available"},
             %{"stage" => "accepted"},
             %{"stage" => "rollback", "old" => true}
           ] =
             target(current, "site")["timeline"]
  end

  test "K69-AC9 a later receipt can fill missing evidence without proving production" do
    config = policy([destination("site", "server")])
    available = receipt("site", "available", Map.delete(common(), "demo"))
    accepted = receipt("site", "accepted", live())
    later = %{accepted | "id" => "site-demo", "proof" => %{"demo" => "evidence/demo.mp4"}}
    assert {:ok, pending} = Targets.preview(config, [available, accepted])
    assert target(pending, "site")["missing"] == ["demo"]
    assert {:ok, report} = Targets.preview(config, [available, accepted, later])
    assert target(report, "site")["status"] == "reported"
    assert target(report, "site")["missing"] == []
    assert length(target(report, "site")["timeline"]) == 3
    assert report["status"] == "incomplete"

    assert {:error, :invalid_transition} =
             Targets.preview(config, [available, accepted, later, %{later | "id" => "site-again"}])
  end

  test "K69-AC10 only the current K65 profile can supply local evidence" do
    start_supervised!(Koba.Jido)
    assert {:ok, local} = Koba.Workflow.check(:koba)
    repo = "NakamaDevs/koba"

    config = %{
      policy([destination("site", "server")])
      | "repository" => repo,
        "revision" => local["tree"][repo],
        "checks" => ~w(diff format criteria)
    }

    assert {:ok, evidence} = Targets.local_checks(config)
    assert evidence["source"] == "local"
    assert evidence["revision"] == config["revision"]
    assert Map.keys(evidence["checks"]) == ~w(criteria diff format)
    assert evidence["checks"]["diff"]["digest"] == hd(local["steps"])["evidence"]["digest"]
    refute Jason.encode!(evidence) =~ File.cwd!()
    assert {:error, :stale_policy} = Targets.local_checks(%{config | "revision" => @revision})
    assert {:error, :missing_check} = Targets.local_checks(%{config | "checks" => ["unknown"]})

    assert {:error, :wrong_repository} =
             Targets.local_checks(%{config | "repository" => "example/repo"})
  end

  test "K69-AC8 read only typed results for the selected ticket and checked revision" do
    config = policy([destination("site", "server")])
    available = receipt("site", "available", common())
    accepted = receipt("site", "accepted", live())
    proof = %{"commit" => @revision, "status" => 0, "delivery_receipts" => [available, accepted]}
    run!(2, [mode: "steps"], [{19, "program", "done", [proof: proof]}])

    run!(1, [mode: "steps", state: "stopped", finished_at: DateTime.utc_now(:second)], [
      {19, "program", "working", [proof: proof]},
      {19, "program", "done", [proof: %{proof | "commit" => String.duplicate("a", 64)}]},
      {19, "program", "done", [proof: Map.put(proof, "status", 1)]},
      {19, "program", "done", [proof: proof, old: true]},
      {19, "claude", "done", [handoff: proof]}
    ])

    assert {:error, :stale_policy} = Targets.for_ticket(config)

    run!(1, [mode: "steps", started_at: DateTime.utc_now(:second)], [
      {19, "program", "done", [proof: proof]}
    ])

    assert {:ok, snapshot} = Targets.for_ticket(config)
    assert snapshot["status"] == "incomplete"
    assert target(snapshot, "site")["status"] == "reported"
    history = target(snapshot, "site")["timeline"]
    assert history == [available, accepted]
  end
end
