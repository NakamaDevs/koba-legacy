defmodule Koba.Work.ProfileTrial do
  @moduledoc """
  Compare two synthetic recovery strategies. Jido stores a claim before the
  calculation and its result after it. This does not execute a model or Pi.

  The faults are `:stopped`, `:quota`, `:hang`, `:worker_killed`, and
  `:coordinator_disconnected`. Each fault comes after half of the operations.

  The time is synthetic too, so two trials with the same input give the same
  result. One call takes `call_ms/0`, and each fault has a fixed time until the
  work can go on. `elapsed_ms` is the time of all calls and of the recovery.
  """

  alias Koba.Workflow.Agent

  @interruptions [:stopped, :quota, :hang, :worker_killed, :coordinator_disconnected]
  # The synthetic milliseconds of one call.
  @call_ms 1_000
  # The synthetic milliseconds from the fault until the work can go on: a new start, the end of a
  # limit, the limit of a call without an answer, a new worker, and a new connection.
  @recovery_ms %{
    stopped: 5_000,
    quota: 60_000,
    hang: 30_000,
    worker_killed: 5_000,
    coordinator_disconnected: 10_000
  }
  # The checkpoint strategy reads its journal before it goes on.
  @journal_ms 1_000

  @doc "The faults that a trial can have."
  def interruptions, do: @interruptions

  @doc "The synthetic milliseconds of one call."
  def call_ms, do: @call_ms

  @doc "Run a new synthetic trial or read its saved result."
  def run(id, input), do: run(id, input, &compare/1)

  @doc false
  def run(id, input, executor) when is_function(executor, 1) do
    if valid?(id, input) do
      key = "profile-trial-" <> digest(id)
      fingerprint = digest(input)

      case Agent.load(key) do
        {:error, :not_found} -> claim(key, fingerprint, input, executor)
        {:ok, record} -> saved(record.events, fingerprint)
        _ -> {:error, :unknown}
      end
    else
      {:error, :invalid_request}
    end
  end

  def run(_, _, _), do: {:error, :invalid_request}

  @doc "The real Pi adapter is unavailable until its pinned runtime is integrated."
  def pi_durable(_input), do: {:error, :unsupported}

  defp claim(key, fingerprint, input, executor) do
    event = %{"kind" => "profile_trial_claim", "fingerprint" => fingerprint}

    case Agent.save(Agent.empty(key), event) do
      {:ok, _} ->
        execute(key, fingerprint, input, executor)

      _ ->
        case Agent.load(key) do
          {:ok, record} -> saved(record.events, fingerprint)
          _ -> {:error, :unknown}
        end
    end
  end

  defp execute(key, fingerprint, input, executor) do
    result = executor.(input) |> Jason.encode!() |> Jason.decode!()

    with {:ok, record} <- Agent.load(key),
         [%{"kind" => "profile_trial_claim", "fingerprint" => ^fingerprint}] <- record.events,
         {:ok, _} <-
           Agent.save(record, %{
             "kind" => "profile_trial_result",
             "fingerprint" => fingerprint,
             "result" => result
           }) do
      {:ok, result}
    else
      _ -> {:error, :unknown}
    end
  rescue
    _ -> {:error, :unknown}
  catch
    _, _ -> {:error, :unknown}
  end

  defp saved(
         [
           %{"kind" => "profile_trial_claim", "fingerprint" => fingerprint},
           %{"kind" => "profile_trial_result", "fingerprint" => fingerprint, "result" => result}
         ],
         fingerprint
       ),
       do: {:ok, result}

  defp saved([%{"kind" => "profile_trial_claim", "fingerprint" => fingerprint}], fingerprint),
    do: {:error, :unknown}

  defp saved(_, _), do: {:error, :identity_mismatch}

  defp compare(input) do
    %{
      source: "synthetic",
      revision: input.revision,
      operations: input.operations,
      budget: input.budget,
      interruption: input.interruption,
      call_ms: @call_ms,
      direct: input |> path(:direct) |> timed(input, :direct),
      checkpoint: input |> path(:checkpoint) |> timed(input, :checkpoint)
    }
  end

  # The time of the calls, and the time from the fault until the work goes on. A path that ended before
  # the fault has no recovery.
  defp timed(result, input, mode) do
    fault? = result.interrupted_calls >= div(input.operations, 2)
    journal = if mode == :checkpoint, do: @journal_ms, else: 0
    recovery = if fault?, do: @recovery_ms[input.interruption] + journal, else: 0

    Map.merge(result, %{
      recovery_ms: recovery,
      elapsed_ms: result.total_calls * @call_ms + recovery
    })
  end

  defp path(input, mode) do
    halfway = div(input.operations, 2)
    completed = min(halfway, input.budget)
    initial = Enum.to_list(1..completed//1)

    cond do
      completed < halfway ->
        result("budget_exhausted", completed, 0, initial)

      input.interruption == :hang and completed < input.budget ->
        result("uncertain", completed + 1, 0, initial)

      input.interruption == :hang ->
        result("budget_exhausted", completed, 0, initial)

      input.interruption == :worker_killed ->
        killed(input, mode, halfway, completed, initial)

      input.interruption == :coordinator_disconnected ->
        disconnected(input, mode, halfway, completed, initial)

      true ->
        pending =
          if mode == :direct,
            do: Enum.to_list(1..input.operations),
            else: Enum.to_list((halfway + 1)..input.operations)

        replayed = Enum.take(pending, input.budget - completed)
        receipts = Enum.uniq(initial ++ replayed) |> Enum.sort()

        status =
          if length(receipts) == input.operations, do: "completed", else: "budget_exhausted"

        result(status, completed, length(replayed), receipts)
    end
  end

  # The worker ends in the middle of the next operation. This call gave no receipt, so its result is not
  # known. The direct program has no journal: it cannot know which operation ran, and it must not do an
  # operation again whose result is not known. The checkpoint strategy reads the journal of the node,
  # finds no receipt for the lost call, and goes on from the last checkpoint.
  defp killed(input, _mode, _halfway, completed, initial) when completed >= input.budget,
    do: "budget_exhausted" |> result(completed, 0, initial) |> Map.put(:lost_calls, 0)

  defp killed(_input, :direct, _halfway, completed, initial),
    do: "uncertain" |> result(completed + 1, 0, initial) |> Map.put(:lost_calls, 1)

  defp killed(input, :checkpoint, halfway, completed, initial) do
    pending = Enum.to_list((halfway + 1)..input.operations)
    replayed = Enum.take(pending, input.budget - completed - 1)
    receipts = Enum.sort(initial ++ replayed)
    status = if length(receipts) == input.operations, do: "completed", else: "budget_exhausted"

    status |> result(completed + 1, length(replayed), receipts) |> Map.put(:lost_calls, 1)
  end

  # The coordinator goes away, and the worker goes on. No call is lost, and no call runs two times. The
  # direct program sends each event only one time, so the coordinator does not get the events of this
  # time, and it has no receipt for them: the result is not known there. The checkpoint strategy keeps
  # the events in its journal, and the coordinator gets them late.
  defp disconnected(input, mode, halfway, completed, initial) do
    pending = Enum.to_list((halfway + 1)..input.operations)
    done = Enum.take(pending, input.budget - completed)
    all? = length(done) == length(pending)

    {status, receipts, missed, delayed} =
      case mode do
        :direct when done == [] -> {"budget_exhausted", initial, 0, 0}
        :direct -> {"uncertain", initial, length(done), 0}
        :checkpoint when all? -> {"completed", initial ++ done, 0, length(done)}
        :checkpoint -> {"budget_exhausted", initial ++ done, 0, length(done)}
      end

    # The calls after the fault are the first run of these operations, and not a replay.
    status
    |> result(completed + length(done), 0, receipts)
    |> Map.merge(%{missed_events: missed, delayed_events: delayed})
  end

  defp result(status, interrupted, replay, receipts) do
    %{
      status: status,
      interrupted_calls: interrupted,
      replay_calls: replay,
      total_calls: interrupted + replay,
      receipts: Enum.map(receipts, &"operation-#{&1}")
    }
  end

  defp valid?(id, input) when is_binary(id) and is_map(input) do
    byte_size(id) in 1..100 and
      Map.keys(input) |> Enum.sort() ==
        Enum.sort([:revision, :operations, :budget, :interruption]) and
      is_binary(input.revision) and byte_size(input.revision) in 1..100 and
      is_integer(input.operations) and input.operations in 2..100 and
      is_integer(input.budget) and input.budget in 1..300 and
      input.interruption in @interruptions
  end

  defp valid?(_, _), do: false

  defp digest(value),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.encode16(case: :lower)
end
