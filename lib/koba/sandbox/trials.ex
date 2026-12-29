defmodule Koba.Sandbox.Trials do
  @moduledoc """
  A durable Jido claim and result for one synthetic QEMU trial.

  A claim is written before launch. An unfinished claim is unknown and is not
  replayed. The caller supplies the same scope and inputs to read a result.
  """

  alias Koba.Sandbox.Qemu
  alias Koba.Workflow.Agent

  @doc "Run or read one trial. A live or lost claim does not start again."
  def run(scope, trial, config), do: run_with(scope, trial, config, &Qemu.run/2, :process)

  @doc false
  def run(scope, trial, config, executor),
    do: run_with(scope, trial, config, executor, :synthetic_fixture)

  defp run_with(scope, trial, config, executor, source) do
    with true <- valid?(scope, trial, config) and is_function(executor, 2) do
      id = id(scope, trial.id)
      fingerprint = digest({scope, trial, config})

      case Agent.load(id) do
        {:error, :not_found} ->
          claim(Agent.empty(id), fingerprint, trial, config, executor, source)

        {:ok, record} ->
          saved(record.events, fingerprint, source)

        _ ->
          {:error, :unknown}
      end
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp claim(record, fingerprint, trial, config, executor, source) do
    event = %{"kind" => "sandbox_claim", "fingerprint" => fingerprint, "trial" => trial.id}

    case Agent.save(record, event) do
      {:ok, _} ->
        result = execute(executor, config, trial, source) |> Jason.encode!() |> Jason.decode!()
        save_result(record.agent.id, fingerprint, result)

      _ ->
        case Agent.load(record.agent.id) do
          {:ok, found} -> saved(found.events, fingerprint, source)
          _ -> {:error, :unknown}
        end
    end
  end

  defp execute(executor, config, trial, source) do
    case executor.(config, trial) do
      {:ok, %{status: status, actual: actual, expected: expected, cleanup: :confirmed} = result}
      when status in [:passed, :failed] and is_integer(actual) and is_integer(expected) and
             expected == div(trial.seed * (trial.seed + 1), 2) and
             ((status == :passed and actual == expected) or
                (status == :failed and actual != expected)) ->
        %{
          "status" => Atom.to_string(status),
          "actual" => actual,
          "expected" => expected,
          "cleanup" => "confirmed",
          "source" => Atom.to_string(source),
          "scratch_id" => result[:scratch_id],
          "asset_digests" => result[:asset_digests],
          "boot_us" => result[:boot_us]
        }

      _ ->
        %{"status" => "unknown", "source" => Atom.to_string(source)}
    end
  rescue
    _ -> %{"status" => "unknown", "source" => Atom.to_string(source)}
  catch
    _, _ -> %{"status" => "unknown", "source" => Atom.to_string(source)}
  end

  defp save_result(id, fingerprint, result) do
    with {:ok, record} <- Agent.load(id),
         [%{"kind" => "sandbox_claim", "fingerprint" => ^fingerprint}] <- record.events,
         {:ok, _} <-
           Agent.save(record, %{
             "kind" => "sandbox_result",
             "fingerprint" => fingerprint,
             "result" => result
           }) do
      {:ok, result}
    else
      _ -> {:error, :unknown}
    end
  end

  defp saved(
         [
           %{"kind" => "sandbox_claim", "fingerprint" => fingerprint},
           %{"kind" => "sandbox_result", "fingerprint" => fingerprint, "result" => result}
         ],
         fingerprint,
         source
       ) do
    if result["source"] == Atom.to_string(source),
      do: {:ok, result},
      else: {:error, :identity_mismatch}
  end

  defp saved([%{"kind" => "sandbox_claim", "fingerprint" => fingerprint}], fingerprint, _source),
    do: {:error, :unknown}

  defp saved(_, _, _), do: {:error, :identity_mismatch}

  @doc "Read the durable events for one scoped trial."
  def history(scope, trial_id) do
    if valid_id?(scope[:workspace]) and valid_id?(scope[:experiment]) and valid_id?(trial_id) do
      case Agent.load(id(scope, trial_id)) do
        {:ok, record} -> {:ok, record.events}
        error -> error
      end
    else
      {:error, :invalid_request}
    end
  end

  defp valid?(scope, trial, config) when is_map(scope) and is_map(trial) and is_map(config) do
    valid_id?(scope[:workspace]) and valid_id?(scope[:experiment]) and valid_id?(trial[:id]) and
      trial[:candidate] in ~w(original candidate) and is_integer(trial[:seed]) and
      trial.seed in 1..100_000 and
      byte_size(:erlang.term_to_binary(config)) <= 16_384
  end

  defp valid?(_, _, _), do: false
  defp valid_id?(text), do: is_binary(text) and text =~ ~r/\A[a-zA-Z0-9-]{1,80}\z/

  defp id(scope, trial_id),
    do: "sandbox-" <> digest({scope.workspace, scope.experiment, trial_id})

  defp digest(value),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.encode16(case: :lower)
end
