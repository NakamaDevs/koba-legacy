defmodule Koba.Outbox do
  @moduledoc """
  A durable queue of local test operations. The only destination is the local fixture.
  K23 still owns all real actions. A lost reply must be reconciled before a retry.
  """

  alias Koba.LocalJournal
  alias Koba.Outbox.{Fixture, Policy}
  alias Koba.Workflow.Projection

  @modes [:ok, :offline, :lost_before, :lost_after, :conflict]
  @adapters if Application.compile_env(:koba, :build) == :test,
              do: [Fixture, Koba.Outbox.GitFixture],
              else: [Fixture]

  def enqueue(intent, policy) do
    with :ok <- validate(intent, policy),
         :ok <- Policy.permit(intent, policy) do
      id = Projection.digest(Map.delete(intent, "digest"))

      entry = %{
        "id" => id,
        "intent" => intent,
        "state" => "queued",
        "reason" => nil,
        "attempt" => 0,
        "receipt" => nil,
        "history" => []
      }

      with {:ok, data} <-
             LocalJournal.update(:outbox, policy["workspace"], fn data ->
               entries = data["entries"] || []

               case Enum.find(entries, &(&1["id"] == id)) do
                 nil -> {:ok, %{"entries" => entries ++ [entry]}}
                 %{"intent" => ^intent} -> {:ok, data}
                 _ -> {:error, :conflict}
               end
             end) do
        {:ok, Enum.find(data["entries"], &(&1["id"] == id))}
      end
    end
  end

  defp validate(intent, policy) do
    cond do
      not Policy.intent?(intent) -> {:error, :invalid_intent}
      not Policy.valid?(policy) -> {:error, :invalid_policy}
      true -> :ok
    end
  end

  def read(workspace) do
    case LocalJournal.read(:outbox, workspace) do
      {:ok, data} -> {:ok, data["entries"]}
      {:error, :not_found} -> {:ok, []}
      error -> error
    end
  end

  def receipt(id), do: Fixture.receipt(id)

  @doc "Reconcile and advance each pending operation at most once in this pass."
  def drain(policy, mode) when mode in @modes do
    if Policy.valid?(policy) do
      with {:ok, entries} <- read(policy["workspace"]),
           :ok <- advance(entries, policy, {Fixture, mode}) do
        read(policy["workspace"])
      end
    else
      {:error, :invalid_policy}
    end
  end

  def drain(_, _), do: {:error, :unknown_fixture}

  @doc "Advance only the recorded operation for this target."
  def reconcile(policy, id, mode, adapter \\ Fixture)

  def reconcile(policy, id, mode, adapter) when mode in @modes and adapter in @adapters do
    with true <- Policy.valid?(policy) || {:error, :invalid_policy},
         {:ok, entries} <- read(policy["workspace"]),
         {:ok, entry} <- find(entries, id),
         :ok <- advance([entry], policy, {adapter, mode}),
         {:ok, updated} <- read(policy["workspace"]) do
      find(updated, id)
    end
  end

  def reconcile(_, _, _, _), do: {:error, :unknown_fixture}

  defp find(entries, id) do
    case Enum.find(entries, &(&1["id"] == id)) do
      nil -> {:error, :not_found}
      entry -> {:ok, entry}
    end
  end

  defp advance(entries, policy, mode) do
    Enum.reduce_while(entries, :ok, fn entry, :ok ->
      case process(entry, policy, mode) do
        :ok -> {:cont, :ok}
        {:error, :changed} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp process(%{"state" => state}, _, _) when state in ~w(delivered conflict), do: :ok

  # Also at the limit of the attempts, a late receipt can confirm the last one.
  defp process(
         %{"state" => state, "attempt" => attempt} = entry,
         policy,
         {adapter, mode} = operation
       )
       when state in ~w(unknown claimed) or (state == "held" and attempt > 0) do
    case adapter.lookup(entry["id"], mode) do
      {:ok, receipt} -> confirm(entry, receipt)
      {:error, :unavailable} -> :ok
      {:error, :not_found} when state == "claimed" -> :ok
      {:error, :not_found} -> send_if_allowed(entry, policy, operation)
      error -> error
    end
  end

  defp process(entry, policy, mode), do: send_if_allowed(entry, policy, mode)

  defp send_if_allowed(entry, policy, {_adapter, mode} = operation) do
    cond do
      entry["attempt"] >= 2 ->
        transition(entry, "held", "retry_limit")

      mode == :offline ->
        :ok

      true ->
        case Policy.permit(entry["intent"], policy) do
          :ok -> send_to_fixture(entry, operation)
          {:error, reason} -> transition(entry, "held", Atom.to_string(reason))
        end
    end
  end

  defp send_to_fixture(entry, {adapter, mode}) do
    claim = %{entry | "attempt" => entry["attempt"] + 1} |> state("claimed", nil)

    with :ok <- save(entry, claim) do
      case adapter.deliver(claim, mode) do
        {:ok, receipt} -> confirm(claim, receipt)
        {:error, :unknown} -> transition(claim, "unknown", "lost_reply")
        error -> error
      end
    end
  end

  defp confirm(entry, receipt) do
    expected = Map.take(entry["intent"], ~w(workspace repository revision digest))
    actual = Map.take(receipt, ~w(workspace repository revision digest))

    if receipt["id"] == entry["id"] and actual == expected do
      save(entry, %{entry | "receipt" => receipt} |> state("delivered", nil))
    else
      transition(entry, "conflict", "receipt_mismatch")
    end
  end

  defp transition(entry, status, reason) do
    if entry["state"] == status and entry["reason"] == reason,
      do: :ok,
      else: save(entry, state(entry, status, reason))
  end

  defp state(entry, status, reason) do
    event = %{"state" => status, "reason" => reason, "attempt" => entry["attempt"]}
    %{entry | "state" => status, "reason" => reason, "history" => entry["history"] ++ [event]}
  end

  # A stale worker cannot change a newer state or use its claim.
  defp save(before, after_change) do
    workspace = before["intent"]["workspace"]

    result =
      LocalJournal.update(:outbox, workspace, fn data ->
        entries = data["entries"]

        if before in entries do
          {:ok,
           %{
             "entries" =>
               Enum.map(entries, fn entry -> if entry == before, do: after_change, else: entry end)
           }}
        else
          {:error, :changed}
        end
      end)

    with {:ok, _} <- result, do: :ok
  end
end
