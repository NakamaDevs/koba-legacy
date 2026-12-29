defmodule Koba.Workflow.Scheduler do
  @moduledoc "Run one bounded batch of pure checks and retain a result for each step."

  alias Koba.Repo
  alias Koba.Workflow.{Local, Projection, SDLC}

  @lock 1_050_065

  # Bound the work across callers. Keep the Jido checkpoint outside the transaction.
  # A competing caller can compute the same pure result. Only one save can commit it.
  def batch(snapshot, steps, retry \\ nil) do
    {:ok, batch} =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [@lock])
        check_batch(snapshot, steps, retry)
      end)

    :telemetry.execute([:koba, :workflow, :checked], %{count: length(steps)}, %{
      revision: snapshot["revision"]
    })

    batch
  end

  defp check_batch(snapshot, steps, retry) do
    policy = hd(steps)["policy"]

    results =
      Task.async_stream(steps, &check(snapshot, &1),
        max_concurrency: policy["workers"],
        timeout: policy["timeout_ms"],
        ordered: true,
        on_timeout: :kill_task
      )
      |> Enum.zip(steps)
      |> Map.new(fn
        {{:ok, result}, step} ->
          {step["id"], result}

        {{:exit, _}, step} ->
          {step["id"], evidence(snapshot, step, "failed", "The local check stopped.")}
      end)

    %{
      "kind" => "batch",
      "revision" => snapshot["revision"],
      "retry" => retry,
      "steps" => Enum.map(steps, & &1["id"]),
      "results" => results
    }
  end

  defp check(%{"profile" => "sdlc"} = snapshot, %{"kind" => "local"} = step) do
    result = SDLC.check(step)
    evidence(snapshot, step, result["outcome"], result["reason"], result)
  end

  defp check(snapshot, %{"kind" => "local"} = step) do
    case Local.check(step["id"]) do
      :ok -> evidence(snapshot, step, "passed", "The local check passed.")
      {:error, _} -> evidence(snapshot, step, "failed", "The local check failed.")
    end
  end

  defp check(snapshot, step) do
    cond do
      step["kind"] == "join" ->
        evidence(snapshot, step, "passed", "All required results passed.")

      step["input"] == step["expect"] ->
        evidence(snapshot, step, "passed", "The two values agree.")

      true ->
        evidence(snapshot, step, "failed", "The two values differ.")
    end
  end

  defp command(%{"kind" => "local", "id" => "diff"}), do: "git diff --check"
  defp command(%{"kind" => "local", "id" => "format"}), do: "Code.format_string!"
  defp command(%{"kind" => "local", "id" => "criteria"}), do: "K65 criteria"
  defp command(%{"kind" => "local", "id" => "guide"}), do: "Koba.Stories.check"
  defp command(%{"kind" => "local", "id" => "upload"}), do: "Count distinct confirmations"
  defp command(%{"kind" => "join"}), do: "join"
  defp command(_), do: "compare"

  @doc false
  def evidence(snapshot, step, outcome, reason, facts \\ %{}) do
    inputs =
      for upstream <- snapshot["steps"], upstream["id"] in step["needs"], into: %{} do
        {upstream["id"], upstream["evidence"]["digest"]}
      end

    result = %{
      "key" => step["key"],
      "revision" => snapshot["revision"],
      "environment" => if(snapshot["profile"] == "koba", do: "local", else: "synthetic"),
      "source" => snapshot["tree"][step["repo"]],
      "repo" => step["repo"],
      "attempt" => step["attempt"] + 1,
      "command" => command(step),
      "outcome" => outcome,
      "reason" => reason,
      "policy" => step["policy"],
      "inputs" => inputs
    }

    result = Map.merge(result, Map.take(facts, ~w(actual expected command worker operation)))
    Map.put(result, "digest", Projection.digest(result))
  end
end
