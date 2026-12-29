defmodule Koba.Work.ProfileTrial do
  @moduledoc """
  Compare two synthetic recovery strategies. Jido stores a claim before the
  calculation and its result after it. This does not execute a model or Pi.
  """

  alias Koba.Workflow.Agent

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
      direct: path(input, :direct),
      checkpoint: path(input, :checkpoint)
    }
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
      input.interruption in [:stopped, :quota, :hang]
  end

  defp valid?(_, _), do: false

  defp digest(value),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.encode16(case: :lower)
end
