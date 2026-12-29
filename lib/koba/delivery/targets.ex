defmodule Koba.Delivery.Targets do
  @moduledoc """
  A read-only view of delivery evidence for one ticket and one source revision.
  A typed receipt is a report. Local checks can prove only a local candidate.
  This view grants no permission to publish, deploy or run a retry.
  """

  import Ecto.Query, only: [from: 2]
  alias Koba.Delivery.Targets.{LocalChecks, Policy, Receipt}
  alias Koba.Repo
  alias Koba.Work.{Attempt, Run}

  @terminal ~w(failed rejected rollback)
  @review ~w(submitted in_review approved)
  @working ~w(working_version working_verification working_receipt working_at)

  @doc "Verify the saved local checks on the exact current source."
  def local_checks(policy), do: LocalChecks.read(policy)

  @next %{
    "pending" => ~w(submitted available failed),
    "submitted" => ~w(in_review approved rejected failed),
    "in_review" => ~w(approved rejected failed),
    "approved" => ~w(available rejected failed),
    "available" => ~w(accepted rollback failed),
    "reported" => ["rollback"]
  }

  @doc "Look again at one destination of the release of a ticket, and at no other one."
  def again(repository, number, destination),
    do: Koba.Delivery.Destinations.again(repository, number, destination)

  @doc "Read the latest typed policy for a ticket. A newer source makes an older policy stale."
  def read(repository, number) do
    number = to_string(number)
    rows = programs(repository, number)
    record = Enum.find(sources(rows, repository, number), &(&1.policy != nil))

    cond do
      record == nil ->
        local_report(repository, number)

      not Policy.valid?(record.policy) ->
        {:error, :invalid_policy}

      record.policy["repository"] != repository or record.policy["number"] != number ->
        {:error, :policy_mismatch}

      record.policy["revision"] != record.revision ->
        {:error, :stale_policy}

      true ->
        project(record.policy, rows)
    end
  end

  @doc """
  Read the last working reports after a newer source without a policy.
  The state of each destination is unknown for that source.
  """
  def superseded(repository, number) do
    number = to_string(number)
    rows = programs(repository, number)
    record = Enum.find(sources(rows, repository, number), &(&1.policy != nil))
    known = for row <- rows, row.policy != nil, into: MapSet.new(), do: row.revision

    rows =
      Enum.reject(
        rows,
        &(successful?(&1) and &1.policy == nil and not MapSet.member?(known, &1.revision))
      )

    with %{policy: %{"repository" => ^repository, "number" => ^number} = policy} <- record,
         {:ok, report} <- project(policy, rows) do
      {:ok, %{report | "version" => nil, "destinations" => unknown(report["destinations"])}}
    else
      nil -> {:error, :not_found}
      {:error, _} = error -> error
      _ -> {:error, :policy_mismatch}
    end
  end

  defp unknown(rows) do
    working = Enum.reduce(rows, %{}, &remember_version/2)

    for row <- rows, row["required"] do
      review = working[{row["id"], row["kind"]}]["earlier_review"] || row["earlier_review"]

      Map.merge(row, %{
        "status" => "unknown",
        "verification" => "pending",
        "version" => nil,
        "published_version" => nil,
        "reason" => "The newer source has no delivery policy.",
        "missing" => [],
        "attempt" => 0,
        "recorded_at" => nil,
        "earlier_review" => review
      })
    end
  end

  defp local_report(repository, number) do
    alias Koba.Workflow

    with true <- Process.whereis(Koba.Jido) != nil,
         {:ok, %{"source" => "synthetic", "targets" => report}} <-
           Workflow.status(Workflow.id(repository, number)),
         true <- is_map(report) and report["repository"] == repository do
      {:ok, report}
    else
      {:ok, %{"targets" => nil}} -> {:error, :receipt_mismatch}
      _ -> {:error, :not_found}
    end
  end

  @doc "Read the completed programs of one ticket under an explicit policy."
  def for_ticket(policy) do
    if Policy.valid?(policy) do
      project(policy, programs(policy["repository"], policy["number"]))
    else
      {:error, :invalid_policy}
    end
  end

  defp programs(repository, number) do
    Repo.all(
      from attempt in Attempt,
        join: run in Run,
        on: run.id == attempt.run_id,
        where: run.repository == ^repository and run.number == ^number,
        where: attempt.kind == "program" and attempt.state in ["done", "failed"],
        order_by: [run.started_at, run.id, attempt.position],
        select: %{
          state: attempt.state,
          finished_at: attempt.finished_at,
          old: attempt.old,
          status: fragment("?->'status'", attempt.proof),
          revision: fragment("?->>'commit'", attempt.proof),
          policy: fragment("?->'delivery_policy'", attempt.proof),
          receipts: fragment("?->'delivery_receipts'", attempt.proof)
        }
    )
  end

  defp successful?(row),
    do: row.state == "done" and not row.old and row.status == 0 and row.finished_at != nil

  # The programs that can name the current source, newest first. A failed program can
  # name a new candidate. It cannot return an older source to the current view.
  defp sources(rows, repository, number) do
    Enum.reduce(rows, [], fn row, sources ->
      candidate? =
        failed_candidate?(row, repository, number) and
          not Enum.any?(sources, &(&1.revision == row.revision))

      if successful?(row) or candidate?, do: [row | sources], else: sources
    end)
  end

  defp failed_candidate?(row, repository, number) do
    not row.old and row.finished_at != nil and Policy.valid?(row.policy) and
      row.policy["repository"] == repository and row.policy["number"] == number and
      row.policy["revision"] == row.revision and is_list(row.receipts) and
      Enum.any?(row.receipts, &terminal?/1)
  end

  defp terminal?(receipt), do: is_map(receipt) and receipt["stage"] in @terminal

  @doc false
  def project(policy, rows) do
    if Policy.valid?(policy) do
      current =
        rows
        |> sources(policy["repository"], policy["number"])
        |> Enum.find(&(&1.revision != nil))

      if current && current.revision != policy["revision"] do
        {:error, :stale_policy}
      else
        by_revision = Enum.group_by(rows, & &1.revision)

        with {:ok, report} <-
               project_receipts(policy, Map.get(by_revision, policy["revision"], [])),
             {:ok, working} <- previous_versions(policy, rows, by_revision, report) do
          destinations = Enum.map(report["destinations"], &keep_previous(&1, working))
          {:ok, %{report | "destinations" => destinations}}
        end
      end
    else
      {:error, :invalid_policy}
    end
  end

  # Validate each earlier release against its own policy. Only its last working report
  # and its open store review can carry forward to a new candidate.
  defp previous_versions(policy, rows, by_revision, current) do
    previous =
      rows
      |> Enum.filter(
        &(successful?(&1) and &1.policy != nil and &1.revision != policy["revision"])
      )
      |> Enum.uniq_by(& &1.revision)

    initial = {:ok, %{}, receipt_ids(current)}

    result =
      Enum.reduce_while(previous, initial, fn row, {:ok, working, seen} ->
        prior = row.policy

        if Policy.valid?(prior) and prior["revision"] == row.revision and
             Map.take(prior, ~w(repository number)) == Map.take(policy, ~w(repository number)) do
          case project_receipts(prior, Map.fetch!(by_revision, row.revision)) do
            {:ok, report} ->
              ids = receipt_ids(report)

              if MapSet.disjoint?(seen, ids) do
                versions = Enum.reduce(report["destinations"], working, &remember_version/2)
                {:cont, {:ok, versions, MapSet.union(seen, ids)}}
              else
                {:halt, {:error, :receipt_conflict}}
              end

            error ->
              {:halt, error}
          end
        else
          {:halt, {:error, :invalid_policy}}
        end
      end)

    with {:ok, working, _} <- result, do: {:ok, working}
  end

  defp receipt_ids(report) do
    for row <- report["destinations"], event <- row["timeline"], into: MapSet.new() do
      event["id"]
    end
  end

  # A rollback removes the working report of its own release only.
  defp remember_version(row, working) do
    key = {row["id"], row["kind"]}
    kept = Map.get(working, key, %{"earlier_review" => nil})

    kept =
      if row["working_version"],
        do: Map.merge(kept, Map.take(row, @working)),
        else: kept

    review =
      cond do
        row["status"] in @review ->
          %{
            "version" => row["version"],
            "status" => row["status"],
            "recorded_at" => row["recorded_at"]
          }

        row["status"] == "pending" ->
          kept["earlier_review"]

        true ->
          nil
      end

    Map.put(working, key, %{kept | "earlier_review" => review})
  end

  defp keep_previous(%{"required" => true} = row, working) do
    kept = Map.get(working, {row["id"], row["kind"]}, %{})
    row = if row["working_version"], do: row, else: Map.merge(row, Map.take(kept, @working))

    if row["status"] == "pending",
      do: %{row | "earlier_review" => kept["earlier_review"]},
      else: row
  end

  defp keep_previous(row, _working), do: row

  defp project_receipts(policy, rows) do
    rows =
      Enum.filter(rows, &(&1.finished_at != nil and &1.receipts != nil))

    if Enum.all?(rows, &is_list(&1.receipts)) do
      receipts =
        for row <- rows,
            receipt <- row.receipts,
            successful?(row) or row.old or terminal?(receipt),
            do: {receipt, row.old, DateTime.to_iso8601(row.finished_at)}

      project_events(policy, receipts)
    else
      {:error, :invalid_receipt}
    end
  end

  @doc "Project ordered receipts. Validation precedes the result, including the status of an excluded destination."
  def preview(policy, receipts) do
    cond do
      not Policy.valid?(policy) ->
        {:error, :invalid_policy}

      not is_list(receipts) or length(receipts) > 512 ->
        {:error, :invalid_receipt}

      true ->
        project_events(policy, Enum.map(receipts, &{&1, false, nil}))
    end
  end

  defp project_events(_policy, events) when length(events) > 512, do: {:error, :invalid_receipt}

  defp project_events(policy, events) do
    destinations = Map.new(policy["destinations"], &{&1["id"], initial(&1, policy)})
    active = for {receipt, false, _at} <- events, into: MapSet.new(), do: receipt

    events =
      Enum.reject(events, fn {receipt, old, _at} -> old and MapSet.member?(active, receipt) end)

    with {:ok, rows, _seen} <-
           Enum.reduce_while(events, {:ok, destinations, %{}}, &record(&1, &2, policy)) do
      ordered = Enum.map(policy["destinations"], &Map.fetch!(rows, &1["id"]))

      {:ok,
       Map.merge(policy, %{
         "destinations" => ordered,
         "status" => "incomplete",
         "source" => "reported"
       })}
    end
  end

  defp initial(destination, policy) do
    row =
      Map.merge(destination, %{
        "revision" => policy["revision"],
        "version" => nil,
        "published_version" => nil,
        "working_version" => nil,
        "working_verification" => nil,
        "working_receipt" => nil,
        "working_at" => nil,
        "earlier_review" => nil,
        "recorded_at" => nil,
        "verification" => "pending",
        "digest" => nil,
        "attempt" => 0,
        "timeline" => [],
        "proof" => %{},
        "retry" => false,
        "missing" => []
      })

    if row["required"] do
      Map.merge(row, %{
        "status" => "pending",
        "reason" => "Wait for evidence.",
        "missing" => Receipt.missing(policy, row)
      })
    else
      Map.merge(row, %{"status" => "excluded", "verification" => "excluded"})
    end
  end

  defp record({receipt, old, at}, {:ok, rows, seen}, policy) do
    with :ok <- Receipt.validate(receipt, policy),
         {:ok, destination} <- fetch(rows, receipt["destination"]) do
      case Map.fetch(seen, receipt["id"]) do
        {:ok, ^receipt} ->
          {:cont, {:ok, rows, seen}}

        {:ok, _other} ->
          {:halt, {:error, :receipt_conflict}}

        :error ->
          case apply_receipt(destination, receipt, policy, if(old, do: :old, else: at)) do
            {:ok, updated} ->
              {:cont,
               {:ok, Map.put(rows, destination["id"], updated),
                Map.put(seen, receipt["id"], receipt)}}

            error ->
              {:halt, error}
          end
      end
    else
      error -> {:halt, error}
    end
  end

  defp fetch(rows, id) do
    case rows[id] do
      %{"required" => true} = destination -> {:ok, destination}
      _ -> {:error, :invalid_receipt}
    end
  end

  defp apply_receipt(destination, receipt, _policy, :old) do
    old = Map.put(receipt, "old", true)
    {:ok, %{destination | "timeline" => destination["timeline"] ++ [old]}}
  end

  defp apply_receipt(destination, receipt, policy, at) do
    next = destination["attempt"] == 0 or destination["retry"]
    prior = if next, do: "pending", else: destination["status"]
    attempt = destination["attempt"] + if(next, do: 1, else: 0)
    stage = receipt["stage"]

    cond do
      receipt["attempt"] != attempt or stage not in Map.get(@next, prior, []) ->
        {:error, :invalid_transition}

      prior == "pending" and stage == "available" and destination["kind"] == "store" ->
        {:error, :invalid_transition}

      not next and destination["digest"] != receipt["digest"] ->
        {:error, :receipt_mismatch}

      true ->
        proof =
          if next, do: receipt["proof"], else: Map.merge(destination["proof"], receipt["proof"])

        published =
          cond do
            stage == "available" -> receipt["version"]
            next -> nil
            true -> destination["published_version"]
          end

        row = %{
          destination
          | "attempt" => attempt,
            "timeline" => destination["timeline"] ++ [receipt],
            "published_version" => published,
            "digest" => receipt["digest"],
            "version" => receipt["version"],
            "proof" => proof,
            "recorded_at" => at,
            "retry" => stage in @terminal
        }

        missing = Receipt.missing(policy, row)
        {status, reason} = decision(stage, missing, receipt["proof"])
        row = %{row | "status" => status, "reason" => reason, "missing" => missing}
        {:ok, verification(row, receipt)}
    end
  end

  defp verification(%{"status" => "reported"} = row, receipt) do
    %{
      row
      | "verification" => "reported",
        "working_version" => row["version"],
        "working_verification" => "reported",
        "working_receipt" => receipt["id"],
        "working_at" => row["recorded_at"]
    }
  end

  defp verification(%{"status" => "rollback"} = row, _receipt) do
    Map.merge(%{row | "verification" => "revoked"}, Map.new(@working, &{&1, nil}))
  end

  defp verification(row, _receipt), do: %{row | "verification" => "pending"}

  defp decision(stage, _, proof) when stage in @terminal, do: {stage, proof["reason"]}

  defp decision("accepted", [], _),
    do: {"reported", "The report is complete. Verify the destination."}

  defp decision("accepted", _, _), do: {"available", "Acceptance needs more evidence."}
  defp decision("available", _, _), do: {"available", "Wait for acceptance."}
  defp decision("approved", _, _), do: {"approved", "Wait for availability."}
  defp decision("in_review", _, _), do: {"in_review", "The store reviews the submission."}
  defp decision("submitted", _, _), do: {"submitted", "Wait for review."}

  @doc """
  Confirm a synthetic destination only after replay of all receipts.
  Each confirmation must match the last active acceptance receipt in full.
  """
  def synthetic(policy, receipts, confirmations)
      when is_list(confirmations) and length(confirmations) <= 32 do
    with {:ok, snapshot} <- preview(policy, receipts),
         {:ok, destinations} <- confirm(snapshot["destinations"], confirmations) do
      {:ok, %{snapshot | "source" => "synthetic", "destinations" => destinations}}
    end
  end

  def synthetic(_, _, _), do: {:error, :invalid_confirmation}

  defp confirm(rows, []), do: {:ok, rows}

  defp confirm(rows, [confirmation | rest]) do
    case Enum.find(rows, &(last_active(&1) === confirmation)) do
      %{"status" => "reported"} = row ->
        accepted = %{
          row
          | "status" => "accepted",
            "reason" => "Synthetic acceptance.",
            "verification" => "synthetic",
            "working_verification" => "synthetic"
        }

        confirm(Enum.map(rows, &if(&1 == row, do: accepted, else: &1)), rest)

      %{"status" => "accepted"} ->
        {:error, :duplicate_confirmation}

      _ ->
        {:error, :stale_confirmation}
    end
  end

  defp last_active(row) do
    row["timeline"] |> Enum.reverse() |> Enum.find(&(&1["old"] != true))
  end

  @doc "A synthetic server, store and package for the example page."
  def demo do
    {policy, receipts} = demo_inputs("example/repo", 1)
    confirmations = Enum.filter(receipts, &(&1["stage"] == "accepted"))
    {:ok, snapshot} = synthetic(policy, receipts, confirmations)
    snapshot
  end

  @doc "Give a synthetic policy and its receipts without a database write."
  def demo_inputs(repository, number) do
    destinations =
      for kind <- ~w(server store homebrew) do
        %{"id" => kind, "kind" => kind, "required" => true, "signature" => false}
      end

    policy = %{
      "repository" => repository,
      "number" => to_string(number),
      "revision" => String.duplicate("a", 40),
      "version" => "1.0.0",
      "checks" => ["verify"],
      "destinations" => destinations
    }

    digest = String.duplicate("b", 64)

    proof = %{
      "checks" => %{"verify" => "passed"},
      "changelog" => "docs/changes.md",
      "demo" => "evidence/demo.mp4"
    }

    live = %{
      "running_digest" => digest,
      "visible_test" => %{"name" => "Open the page", "outcome" => "passed"}
    }

    receipts =
      for {id, stage, data} <- [
            {"server", "available", proof},
            {"server", "accepted", live},
            {"store", "submitted", proof},
            {"store", "in_review", %{}},
            {"homebrew", "failed", %{"reason" => "The package did not install."}}
          ] do
        Map.merge(Map.take(policy, ~w(repository number revision version)), %{
          "id" => "#{id}-#{stage}",
          "destination" => id,
          "stage" => stage,
          "attempt" => 1,
          "digest" => digest,
          "proof" => data
        })
      end

    {policy, receipts}
  end
end
