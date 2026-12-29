defmodule Koba.Computers.Recovery do
  @moduledoc """
  Read the inventory of one computer and simulate recovery with fixed local examples.
  See K78. No operation here changes a computer, a run or the inventory. Only `record/7` and `resolve/2`
  save something: the local record of an example, and the end of a record that has no end.
  """

  alias Koba.LocalJournal

  @max_inventory_age 600
  @max_check_age 60
  @backoff 5
  @max_records 100
  @key ~r/\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z/
  @fixtures [:success, :retry, :failure, :probe_failed]

  @doc """
  Give the status and next step for one computer from `Computers.list/0` and the IDs
  from `Connections.list/0`. This also works for computers without clones.
  """
  def summary(computer, connected, now \\ DateTime.utc_now()) do
    summary(computer, connected, now, %{})
  end

  @doc """
  Include independent checks. Each source supplies `{computer_id, observed_at, value}`.
  The route reports `:reachable` or `:unreachable`. Health and supervisor each report
  `:ok` or `{:failed, target}` for a service or runner. Power and console report `:on`
  or `:off`. Runs reports `:idle` or `:active`.
  """
  def summary(computer, connected, now, evidence) do
    checks = checks(computer.id, now, evidence)
    report(computer, connected, now, checks)
  end

  defp report(computer, connected, now, checks) do
    {status, next_step} = diagnose(computer, computer.id in connected, now, checks)

    %{
      computer_id: computer.id,
      status: status,
      next_step: next_step,
      action: :none,
      result: :read_only,
      attempts: 0,
      probe: :not_run,
      retry_after_seconds: nil
    }
  end

  defp checks(id, now, evidence) when is_map(evidence) do
    for source <- [:route, :health, :supervisor, :power, :console, :runs], into: %{} do
      value =
        case Map.get(evidence, source) do
          {^id, %DateTime{} = at, value} ->
            age = DateTime.diff(now, at, :microsecond)
            if age >= 0 and age < @max_check_age * 1_000_000, do: value

          _ ->
            nil
        end

      {source, value}
    end
  end

  defp checks(id, now, _), do: checks(id, now, %{})

  defp diagnose(computer, connected?, now, checks) do
    %{power: power, console: console, route: route, health: health, supervisor: supervisor} =
      checks

    cond do
      :off in [power, console] and
          (connected? or route == :reachable or :on in [power, console]) ->
        {:conflicting_evidence, "Check the power and the connection again."}

      power == :off and console == :off ->
        {:powered_off, "Ask the owner to review the power policy."}

      :off in [power, console] ->
        {:power_unconfirmed, "Confirm the power state with a second check."}

      route == :unreachable ->
        {:route_unreachable, "Check the route to the computer."}

      health != nil and supervisor != nil and health != supervisor ->
        {:conflicting_evidence, "Compare the health and supervisor reports."}

      route == :reachable and health == supervisor and health == {:failed, :service} ->
        {:service_failed, "Check the service policy and active runs."}

      route == :reachable and health == supervisor and health == {:failed, :runner} ->
        {:runner_failed, "Check the runner policy and active runs."}

      match?({:failed, _}, health) or match?({:failed, _}, supervisor) ->
        {:unconfirmed_failure, "Confirm the route and compare the two failure reports."}

      true ->
        telemetry(computer.state, connected?, now)
    end
  end

  defp telemetry(%{read_at: %DateTime{} = at, rex: rex}, true, now) do
    age = DateTime.diff(now, at, :microsecond)

    cond do
      age < 0 ->
        {:missing_telemetry, "Check the clock and request a new inventory."}

      age >= @max_inventory_age * 1_000_000 ->
        {:stale_telemetry, "Check the last inventory update."}

      rex != "works" ->
        {:rex_unavailable, "Check the Rex status on the computer."}

      true ->
        {:current, "Use the current inventory to check the available copies."}
    end
  end

  defp telemetry(_, _, _),
    do: {:missing_telemetry, "Check the connector and the last inventory update."}

  @doc """
  Try one synthetic recovery. Only a literal true in the policy permits the named target.
  The fixtures are `:success`, `:retry`, `:failure` and `:probe_failed`. The retry advances
  the example clock by five seconds. This function saves nothing. See `record/7`.
  """
  def simulate(computer, connected, now, evidence, policy, fixture) do
    checks = checks(computer.id, now, evidence)
    report = report(computer, connected, now, checks)
    target = target(report.status)

    cond do
      fixture not in @fixtures ->
        %{report | result: :invalid_fixture}

      target == nil ->
        %{report | result: :blocked}

      checks.runs == :active ->
        %{report | result: :active_run, next_step: "Wait for the active run to end."}

      checks.runs != :idle ->
        %{report | result: :unknown_runs, next_step: "Check for active runs."}

      not is_map(policy) or Map.get(policy, target) != true ->
        %{report | result: :policy_denied, next_step: "Check the recovery policy."}

      target == :power ->
        %{report | result: :manual_review}

      true ->
        attempt(%{report | action: target}, now, evidence, fixture)
    end
  end

  @doc """
  Do `simulate/6` once for this key, and keep the record through a restart. A repeat gives the first record.
  Koba saves the start before the example. If the end is not there, the result is unknown, and the computer
  gets no other attempt.
  """
  def record(key, computer, connected, now, evidence, policy, fixture) do
    started = %{
      "id" => key,
      "at" => DateTime.to_iso8601(now),
      "state" => "started",
      "report" => nil
    }

    with true <- (is_binary(key) and key =~ @key) || {:error, :invalid},
         {:ok, _} <- LocalJournal.update(:recovery, computer.id, &start(&1, started)) do
      report = simulate(computer, connected, now, evidence, policy, fixture)
      # The same form before and after the database.
      report = report |> Jason.encode!() |> Jason.decode!()
      finished = %{started | "state" => "finished", "report" => report}

      with {:ok, _} <- LocalJournal.update(:recovery, computer.id, &finish(&1, started, finished)),
           do: {:ok, finished}
    else
      {:error, {:finished, record}} -> {:ok, record}
      error -> error
    end
  end

  @doc "The saved records of one computer, the oldest first."
  def history(computer_id) do
    case LocalJournal.read(:recovery, computer_id) do
      {:ok, data} -> {:ok, data["records"]}
      {:error, :not_found} -> {:ok, []}
      error -> error
    end
  end

  @doc """
  End the record that has a start and no end. The result of that attempt stays unknown, and the record
  says so. After this, the computer can get a new attempt. Without an open record, nothing changes.
  """
  def resolve(computer_id, now \\ DateTime.utc_now()) do
    ended_at = DateTime.to_iso8601(now)

    result =
      LocalJournal.update(:recovery, computer_id, fn data ->
        records = data["records"] || []

        if Enum.any?(records, &(&1["state"] == "started")),
          do: {:ok, %{"records" => Enum.map(records, &end_record(&1, ended_at))}},
          else: {:error, :none}
      end)

    with {:ok, data} <- result,
         do: {:ok, Enum.find(data["records"], &(&1["ended_at"] == ended_at))}
  end

  defp end_record(%{"state" => "started"} = record, ended_at),
    do: record |> Map.put("state", "ended") |> Map.put("ended_at", ended_at)

  defp end_record(record, _ended_at), do: record

  @doc """
  What a page shows for one computer: the status with its cause and its next check, the saved records with
  the newest first, and the record that has no end. A journal that Koba cannot read gives `problem`.
  """
  def page(computer, connected, now \\ DateTime.utc_now()) do
    report = summary(computer, connected, now)

    {records, problem} =
      case history(computer.id) do
        {:ok, records} -> {records, nil}
        _error -> {[], "Koba cannot read the saved records now."}
      end

    %{
      status: report.status,
      cause: cause(report.status),
      next_step: report.next_step,
      records: Enum.reverse(records),
      open: unresolved(records),
      problem: problem
    }
  end

  @doc "The record that has a start and no end, or nil."
  def unresolved(records), do: Enum.find(records, &(&1["state"] == "started"))

  @causes %{
    current: "All is current",
    missing_telemetry: "No telemetry",
    stale_telemetry: "Old telemetry",
    rex_unavailable: "Rex does not work",
    route_unreachable: "No route to the computer",
    service_failed: "A service stopped",
    runner_failed: "A runner failed",
    unconfirmed_failure: "A failure that is not confirmed",
    powered_off: "The computer is off",
    power_unconfirmed: "The power state is not confirmed",
    conflicting_evidence: "The checks do not agree"
  }

  @doc "The cause of a status in plain words. A saved record has the status as a text."
  def cause(status) when is_atom(status), do: Map.get(@causes, status, "Not known")

  def cause("" <> status) do
    case Enum.find(@causes, fn {name, _text} -> Atom.to_string(name) == status end) do
      {_name, text} -> text
      nil -> "Not known"
    end
  end

  def cause(_status), do: "Not known"

  @results %{
    "recovered" => "Recovered, and the check passed",
    "unverified" => "Restarted, but the check failed",
    "failed" => "Both attempts failed",
    "blocked" => "No repair is possible for this cause",
    "active_run" => "Not tried, because a run was active",
    "unknown_runs" => "Not tried, because the runs were not known",
    "policy_denied" => "Not tried, because the policy does not permit it",
    "manual_review" => "A person must review the power",
    "expired_evidence" => "Stopped, because the checks were too old",
    "invalid_fixture" => "The example was not valid",
    "read_only" => "Only read"
  }

  @doc "What a saved record says about its result, in plain words."
  def result(%{"state" => "started"}),
    do: "Started, and no end is saved. The result is not known"

  def result(%{"state" => "ended"}), do: "Ended by a person. The result is not known"

  def result(%{"report" => %{"result" => result}}),
    do: Map.get(@results, to_string(result), "Not known")

  def result(_record), do: "Not known"

  defp start(data, started) do
    records = data["records"] || []

    cond do
      Enum.any?(records, &(&1["state"] == "started")) -> {:error, :unresolved}
      record = Enum.find(records, &(&1["id"] == started["id"])) -> {:error, {:finished, record}}
      length(records) >= @max_records -> {:error, :limit}
      true -> {:ok, %{"records" => records ++ [started]}}
    end
  end

  defp finish(%{"records" => records}, started, finished) do
    if started in records,
      do: {:ok, %{"records" => Enum.map(records, &if(&1 == started, do: finished, else: &1))}},
      else: {:error, :changed}
  end

  defp target(:service_failed), do: :service
  defp target(:runner_failed), do: :runner
  defp target(:powered_off), do: :power
  defp target(_), do: nil

  # Only a definite failure before the restart can lead to a second attempt.
  defp attempt(report, now, evidence, fixture) do
    first = %{report | attempts: 1}

    case restart(first, fixture) do
      :accepted ->
        verify(first, fixture)

      :failed ->
        retry(first, checks(report.computer_id, DateTime.add(now, @backoff), evidence), fixture)
    end
  end

  defp retry(first, checks, fixture) do
    failure = {:failed, first.action}
    second = %{first | attempts: 2, retry_after_seconds: @backoff}

    cond do
      checks.runs != :idle ->
        %{first | result: :unknown_runs, next_step: "Check for active runs again."}

      checks.route != :reachable or checks.health != failure or checks.supervisor != failure ->
        %{first | result: :expired_evidence, next_step: "Repeat the independent checks."}

      restart(second, fixture) == :failed ->
        %{second | result: :failed, next_step: "Review both failed attempts."}

      true ->
        verify(second, fixture)
    end
  end

  defp verify(report, fixture) do
    case probe(report.action, fixture) do
      :passed ->
        %{
          report
          | probe: :passed,
            result: :recovered,
            next_step: "Check the next inventory update."
        }

      :failed ->
        %{report | probe: :failed, result: :unverified, next_step: "Check the target again."}
    end
  end

  # The adapter accepts only fixed examples. A reply to a restart is separate from the probe.
  defp restart(%{action: target, attempts: count}, fixture) when target in [:service, :runner] do
    if fixture == :failure or (fixture == :retry and count == 1), do: :failed, else: :accepted
  end

  defp probe(target, :probe_failed) when target in [:service, :runner], do: :failed

  defp probe(target, fixture)
       when target in [:service, :runner] and fixture in [:success, :retry],
       do: :passed
end
