defmodule Koba.Workflow.SDLC do
  @moduledoc """
  The fixed local delivery example. The checkout checks are real. The upload,
  correction and destination are synthetic. No step can start a repository program.
  """

  alias Koba.{LocalJournal, Outbox, Stories, Workflow}
  alias Koba.Delivery.Targets
  alias Koba.Workflow.Projection

  @repository "example/orbit"
  @guide "example/guide"
  @destinations ~w(fixture archive)
  @events [{:send, "A"}, {:send, "B"}, {:confirm, "A"}, {:confirm, "B"}, {:confirm, "A"}]
  @story """
  ```story
  Story: J01 Count uploads
    When a confirmation arrives twice,
    I want a single result,
    so I can see how many uploads succeeded.
    Checks: J01-AC1
  ```

  ```gherkin
  Scenario: J01-AC1 A repeated confirmation
    Given two uploads
    When one confirmation arrives twice
    Then the count is two
  ```
  """

  def id(number), do: Workflow.id(@repository, number)

  def verify_checkout(checkout) do
    repo = checkout["issue"]["repo"]

    policy = %{
      "repository" => repo,
      "number" => checkout["issue"]["number"],
      "revision" => checkout["tree"][repo],
      "version" => "local",
      "checks" => ~w(diff format criteria),
      "destinations" => [
        %{"id" => "fixture", "kind" => "package", "required" => true, "signature" => false}
      ]
    }

    with {:ok, candidate} <- Targets.local_checks(policy) do
      checks =
        for step <- checkout["steps"],
            step["kind"] == "local",
            into: %{},
            do: {step["id"], step["evidence"]}

      if candidate["workflow"] == checkout["id"] and
           candidate["plan_revision"] == checkout["revision"] and
           candidate["checks"] == checks, do: :ok, else: {:error, :changed_input}
    end
  end

  defp context(checkout) do
    %{
      "id" => checkout["id"],
      "revision" => checkout["revision"],
      "digest" => List.last(checkout["steps"])["evidence"]["digest"]
    }
  end

  def plan(number, checkout, version) do
    context = context(checkout)
    guide = Projection.digest({@story, context})

    upload = %{
      "id" => "upload",
      "repo" => @repository,
      "kind" => "local",
      "needs" => [],
      "criteria" => ["upload"],
      "input" => version
    }

    guide_step = %{
      "id" => "guide",
      "repo" => @guide,
      "kind" => "local",
      "needs" => [],
      "criteria" => ["guide"],
      "input" => guide
    }

    join = %{
      "id" => "join",
      "repo" => @repository,
      "kind" => "join",
      "needs" => ~w(upload guide),
      "criteria" => ["join"]
    }

    %{
      "id" => id(number),
      "profile" => "sdlc",
      "revision" => 1,
      "checkout" => context,
      "issue" => %{
        "repo" => @repository,
        "number" => number,
        "title" => "Count each confirmation once."
      },
      "scope" => "Check the upload and its guide.",
      "exclusions" => ["External delivery"],
      "tree" => %{@repository => Projection.digest(artifact(version)), @guide => guide},
      "targets" => %{@repository => "local", @guide => "local"},
      "questions" => %{},
      "acceptance" => %{
        "upload" => "A repeated confirmation counts once.",
        "guide" => "The guide has a matching example.",
        "join" => "Both checks pass."
      },
      "done" => ~w(upload guide join),
      "steps" => [upload, guide_step, join]
    }
  end

  defp artifact(version), do: %{"name" => "uploads", "version" => version}

  def check(%{"id" => "guide"}) do
    files = [{"guide.md", @story}]
    result = Stories.check(files)

    if result == {:ok, files},
      do: %{"outcome" => "passed", "reason" => "The story and its example agree."},
      else: %{"outcome" => "failed", "reason" => "The guide needs a correction."}
  end

  def check(%{"id" => "upload", "input" => version}) do
    actual = count(artifact(version))

    {outcome, reason} =
      if actual == 2,
        do: {"passed", "Each upload counts once."},
        else: {"failed", "The counter includes a repeated confirmation."}

    %{"outcome" => outcome, "reason" => reason, "actual" => actual, "expected" => 2}
  end

  # The original counts every confirmation. The correction counts distinct upload IDs.
  defp count(%{"name" => "uploads", "version" => "original"}) do
    Enum.count(@events, fn {event, _} -> event == :confirm end)
  end

  defp count(%{"name" => "uploads", "version" => "corrected"}) do
    ids = for {:confirm, id} <- @events, into: MapSet.new(), do: id
    MapSet.size(ids)
  end

  def resume(%{"status" => "passed", "profile" => "sdlc"} = snapshot) do
    with {:ok, checkout} <- Workflow.read(snapshot["checkout"]["id"]),
         true <- context(checkout) == snapshot["checkout"],
         :ok <- verify_checkout(checkout),
         {:ok, ^snapshot} <- Workflow.read(snapshot["id"]) do
      deliver(snapshot)
    else
      false -> {:error, :changed_input}
      {:ok, _} -> {:error, :stale_revision}
      error -> error
    end
  end

  def resume(_), do: {:error, :invalid_plan}

  def deliver(%{"status" => "passed", "profile" => "sdlc"} = snapshot) do
    id = snapshot["id"]
    version = hd(snapshot["steps"])["input"]
    candidate = artifact(version)
    digest = Projection.digest(candidate)

    policy = %{
      "workspace" => id,
      "repositories" => %{
        @repository => %{"revision" => digest, "actions" => ["git"], "protected" => ["main"]}
      }
    }

    intent = %{
      "workspace" => id,
      "repository" => @repository,
      "revision" => digest,
      "ticket" => to_string(snapshot["issue"]["number"]),
      "action" => "git",
      "target" => "fixture",
      "digest" => digest
    }

    with true <- version == "corrected" and digest == snapshot["tree"][@repository],
         {:ok, _} <- stage(id, candidate),
         :ok <- deliver_targets(intent, policy) do
      if Process.whereis(Koba.PubSub), do: Koba.Work.broadcast()
      :ok
    else
      false -> {:error, :changed_input}
      error -> error
    end
  end

  def deliver(_), do: {:error, :checks_failed}

  defp deliver_targets(intent, policy) do
    results =
      for target <- @destinations do
        with {:ok, entry} <- Outbox.enqueue(%{intent | "target" => target}, policy),
             {:ok, receipt} <- reconcile(entry, policy),
             {:ok, _} <- verify(intent["workspace"], receipt, target) do
          :ok
        end
      end

    Enum.find(results, :ok, &(&1 != :ok))
  end

  defp stage(id, artifact) do
    LocalJournal.update(:pilot, id, fn
      data when data == %{} -> {:ok, %{"artifact" => artifact}}
      %{"artifact" => ^artifact} = data -> {:ok, data}
      _ -> {:error, :conflict}
    end)
  end

  defp reconcile(%{"state" => "queued"} = entry, policy) do
    # The fixture stores the receipt but loses the reply. A new process can resume here.
    with {:ok, %{"state" => "queued"}} <- Outbox.reconcile(policy, entry["id"], :offline),
         {:ok, %{"state" => "unknown"}} <- Outbox.reconcile(policy, entry["id"], :lost_after) do
      event = if entry["intent"]["target"] == "fixture", do: :lost_reply, else: :archive_reply
      :telemetry.execute([:koba, :workflow, event], %{count: 1}, %{id: entry["id"]})
      reconcile(%{entry | "state" => "unknown"}, policy)
    else
      {:ok, %{"state" => "delivered", "receipt" => receipt}} -> {:ok, receipt}
      {:ok, _} -> {:error, :unknown}
      error -> error
    end
  end

  defp reconcile(%{"state" => "delivered", "receipt" => receipt}, _), do: {:ok, receipt}

  defp reconcile(%{"state" => state} = entry, policy) when state in ~w(claimed unknown) do
    case Outbox.reconcile(policy, entry["id"], :ok) do
      {:ok, %{"state" => "delivered", "receipt" => receipt}} -> {:ok, receipt}
      {:ok, _} -> {:error, :unknown}
      error -> error
    end
  end

  defp reconcile(_, _), do: {:error, :conflict}

  defp proof_key("fixture"), do: "verification"
  defp proof_key("archive"), do: "archive_verification"

  defp verify(id, receipt, target) do
    with :ok <- match_receipt(id, receipt) do
      LocalJournal.update(:pilot, id, fn data ->
        key = proof_key(target)

        with {:ok, proof} <- post_check(data, receipt, key) do
          {:ok, Map.put(data, key, proof)}
        end
      end)
    end
  end

  defp match_receipt(id, receipt) do
    with {:ok, ^receipt} <- Outbox.receipt(receipt["id"]),
         true <-
           receipt["source"] == "fixture" and receipt["workspace"] == id and
             receipt["repository"] == @repository and receipt["writes"] == 1 and
             receipt["revision"] == receipt["digest"] do
      :ok
    else
      {:ok, _} -> {:error, :receipt_mismatch}
      false -> {:error, :receipt_mismatch}
      error -> error
    end
  end

  defp post_check(data, receipt, key) do
    artifact = data["artifact"]

    proof = %{
      "source" => "fixture",
      "outcome" => "passed",
      "digest" => receipt["digest"],
      "operation" => receipt["id"],
      "actual" => 2,
      "expected" => 2
    }

    cond do
      artifact != artifact("corrected") or Projection.digest(artifact) != receipt["digest"] ->
        {:error, :receipt_mismatch}

      data[key] == proof ->
        {:ok, proof}

      data[key] != nil ->
        {:error, :receipt_mismatch}

      count(artifact) != 2 ->
        {:error, :verification_failed}

      true ->
        {:ok, proof}
    end
  end

  def status(snapshot, events) do
    id = snapshot["id"]

    with {:ok, checkout} <- Workflow.read(snapshot["checkout"]["id"]),
         {:ok, entries} <- Outbox.read(id),
         {:ok, data} <- staged(id) do
      destination = Enum.find(entries, &(&1["intent"]["target"] == "fixture"))
      verification = data["verification"]
      targets = target_report(snapshot, entries, data)

      status =
        cond do
          checkout["status"] != "passed" or context(checkout) != snapshot["checkout"] ->
            "unknown"

          Enum.any?(entries, &(&1["state"] in ~w(unknown claimed))) ->
            "unknown"

          Enum.any?(entries, &(&1["state"] in ~w(conflict held))) ->
            "failed"

          snapshot["status"] == "failed" ->
            "failed"

          targets == nil ->
            "unknown"

          snapshot["status"] == "passed" and
              Enum.all?(targets["destinations"], &(&1["status"] == "available")) ->
            "verified"

          true ->
            "running"
        end

      {:ok,
       %{
         "source" => "synthetic",
         "status" => status,
         "workflow" => snapshot,
         "checkout" => checkout,
         "history" => events,
         "destination" => destination,
         "targets" => targets,
         "verification" => verification
       }}
    end
  end

  defp target_report(snapshot, entries, data) do
    policy = %{
      "repository" => @repository,
      "number" => to_string(snapshot["issue"]["number"]),
      "revision" => snapshot["tree"][@repository],
      "version" => "corrected",
      "checks" => ["upload", "guide", "join"],
      "destinations" => [
        %{"id" => "fixture", "kind" => "server", "required" => true, "signature" => false},
        %{"id" => "archive", "kind" => "archive", "required" => true, "signature" => false}
      ]
    }

    with {:ok, rows} <- receipts(snapshot, entries, data, policy),
         {:ok, report} <- Targets.preview(policy, rows) do
      %{report | "source" => "synthetic"}
    else
      _ -> nil
    end
  end

  defp receipts(snapshot, entries, data, policy) do
    delivered = Enum.filter(entries, &(&1["state"] == "delivered"))
    fields = Map.take(policy, ~w(repository number revision version))

    Enum.reduce_while(delivered, {:ok, []}, fn entry, {:ok, rows} ->
      receipt = entry["receipt"]
      target = entry["intent"]["target"]

      if target in @destinations and valid_receipt?(snapshot, entry, data, target) do
        base =
          Map.merge(fields, %{
            "destination" => target,
            "attempt" => 1,
            "digest" => receipt["digest"]
          })

        checks = Map.new(snapshot["steps"], &{&1["id"], &1["status"]})

        available =
          Map.merge(base, %{
            "id" => receipt["id"],
            "stage" => "available",
            "proof" => %{"checks" => checks}
          })

        accepted =
          Map.merge(base, %{
            "id" => target <> "-verified",
            "stage" => "accepted",
            "proof" => acceptance(target, receipt["digest"])
          })

        {:cont, {:ok, rows ++ [available, accepted]}}
      else
        {:halt, {:error, :receipt_mismatch}}
      end
    end)
  end

  defp valid_receipt?(snapshot, entry, data, target) do
    receipt = entry["receipt"]
    key = proof_key(target)
    digest = snapshot["tree"][@repository]
    intent = entry["intent"]

    intent["target"] == target and intent["ticket"] == to_string(snapshot["issue"]["number"]) and
      intent["workspace"] == snapshot["id"] and intent["repository"] == @repository and
      intent["revision"] == digest and intent["digest"] == digest and intent["action"] == "git" and
      receipt["digest"] == digest and entry["id"] == receipt["id"] and
      match_receipt(snapshot["id"], receipt) == :ok and is_map(data[key]) and
      post_check(data, receipt, key) == {:ok, data[key]}
  end

  defp acceptance("fixture", digest) do
    %{
      "running_digest" => digest,
      "visible_test" => %{"name" => "Count uploads", "outcome" => "passed"}
    }
  end

  defp acceptance("archive", _), do: %{}

  defp staged(id) do
    case LocalJournal.read(:pilot, id) do
      {:error, :not_found} -> {:ok, %{}}
      error -> error
    end
  end
end
