defmodule Koba.Workflow.Projection do
  @moduledoc "Rebuild the current plan from its recorded decisions and evidence."

  alias Koba.Workflow.Plan

  @lookups 3
  @order ~w(failed ready unknown running held blocked waiting)

  @doc "The number of automatic lookups for a lost result."
  def lookups, do: @lookups

  @doc "Compare a saved time with the clock."
  def past?(time, now) do
    {:ok, time, _} = DateTime.from_iso8601(time)
    DateTime.compare(time, now) != :gt
  end

  def replay(events) do
    Enum.reduce(events, %{results: %{}, attempts: %{}, claims: %{}, worker: nil}, fn
      %{"kind" => "plan", "plan" => plan}, state ->
        revised = Map.put(state, :plan, plan)
        # A step that leaves the graph cannot bring its old evidence back later.
        steps = snapshot(revised)["steps"]

        retained =
          for step <- steps, step["evidence"] != nil, into: %{} do
            {step["id"], state.results[step["id"]]}
          end

        claims = for step <- steps, step["claim"], into: %{}, do: {step["id"], step["claim"]}
        %{revised | results: retained, claims: claims}

      %{"kind" => "batch", "results" => results}, state ->
        attempts = Map.new(results, fn {id, result} -> {id, result["attempt"]} end)

        %{
          state
          | results: Map.merge(state.results, results),
            attempts: Map.merge(state.attempts, attempts),
            claims: Map.drop(state.claims, Map.keys(results))
        }

      %{"claims" => claims, "worker" => worker}, state ->
        attempts = Map.new(claims, fn {id, claim} -> {id, claim["attempt"]} end)

        %{
          state
          | results: Map.drop(state.results, Map.keys(claims)),
            attempts: Map.merge(state.attempts, attempts),
            claims: Map.merge(state.claims, claims),
            worker: worker
        }
    end)
  end

  def snapshot(state, now \\ DateTime.utc_now()) do
    plan = state.plan
    claims = Map.get(state, :claims, %{})

    {steps, _} =
      Enum.map_reduce(Plan.steps(plan), %{}, fn step, prior ->
        id = step["id"]
        inputs = Enum.map(step["needs"], &Map.fetch!(prior, &1))
        policy = policy(plan, step)
        criteria = Map.take(plan["acceptance"], step["criteria"])
        source = plan["tree"][step["repo"]]

        key =
          digest(
            {plan["scope"], plan["exclusions"], source, step, criteria, policy,
             Enum.map(inputs, & &1["key"])}
          )

        result = state.results[id]
        evidence = if valid?(result, key, inputs), do: result
        claim = claims[id]
        claim = if claim && claim["key"] == key, do: claim
        {status, reason, wake} = decision(step, inputs, policy, evidence, claim, now)

        row =
          Map.merge(step, %{
            "key" => key,
            "attempt" => Map.get(state.attempts, id, 0),
            "policy" => policy,
            "status" => status,
            "reason" => reason,
            "wake_at" => wake,
            "evidence" => evidence
          })

        row = if claim, do: Map.put(row, "claim", claim), else: row
        {row, Map.put(prior, id, row)}
      end)

    statuses = Enum.map(steps, & &1["status"])
    status = Enum.find(@order, "passed", &(&1 in statuses))
    snapshot = %{plan | "steps" => steps} |> Map.put("status", status)
    snapshot = Map.put(snapshot, "wake_at", next_wake(steps))
    if state[:worker], do: Map.put(snapshot, "worker", state.worker), else: snapshot
  end

  defp next_wake(steps) do
    steps
    |> Enum.map(& &1["wake_at"])
    |> Enum.reject(&is_nil/1)
    |> Enum.min_by(&DateTime.from_iso8601/1, &earlier?/2, fn -> nil end)
  end

  defp earlier?({:ok, first, _}, {:ok, second, _}), do: DateTime.compare(first, second) != :gt

  defp valid?(nil, _key, _inputs), do: false

  defp valid?(result, key, inputs) do
    result["key"] == key and result["digest"] == digest(Map.delete(result, "digest")) and
      result["outcome"] in ~w(passed failed) and Enum.all?(inputs, &(&1["status"] == "passed")) and
      result["inputs"] == Map.new(inputs, &{&1["id"], &1["evidence"]["digest"]})
  end

  defp policy(plan, step) do
    holds = plan["holds"]
    action = step["action"] || step["kind"]

    reason =
      cond do
        holds["workspace"] -> "The workspace is on hold."
        step["repo"] in (holds["repositories"] || []) -> "The repository is on hold."
        step["id"] in (holds["steps"] || []) -> "The step is on hold."
        plan["questions"][step["id"]] -> "An open question needs an answer."
        action in (holds["actions"] || []) -> "The action is on hold."
        action == "release" -> "Check the exact revision and the release rules."
        action == "deploy" -> "Deployment needs its own authorization."
        action == "acceptance" -> "Check the running artifact and a visible result."
        true -> nil
      end

    %{
      "action" => action,
      "hold" => reason,
      "workers" => plan["workers"],
      "timeout_ms" => plan["timeout_ms"],
      "retries" => 1,
      "tokens" => 0,
      "cost" => 0,
      "program_files" => 0
    }
  end

  defp decision(step, inputs, policy, evidence, claim, now) do
    {status, reason} = decision(step, inputs, policy, evidence)

    if claim && status == "ready",
      do: claimed(claim, now),
      else: {status, reason, nil}
  end

  defp claimed(%{"state" => "absent"}, _now),
    do: {"ready", "No result exists. The same operation can start again.", nil}

  defp claimed(%{"state" => "lost", "lookups" => count}, _now) when count >= @lookups,
    do: {"unknown", "Koba cannot confirm the result. Check it by hand.", nil}

  defp claimed(%{"state" => "lost", "wake_at" => wake}, _now),
    do: {"unknown", "The worker stopped. Look for its result.", wake}

  defp claimed(%{"state" => state, "wake_at" => wake}, now) do
    case {state, past?(wake, now)} do
      {"running", false} -> {"running", "The worker has this step.", wake}
      {"running", true} -> {"unknown", "The worker stopped. Look for its result.", nil}
      {"held", false} -> {"held", "The quota is used. Wait for the wake time.", wake}
      {"held", true} -> {"ready", "The quota wait is complete.", nil}
    end
  end

  defp decision(step, inputs, policy, evidence) do
    cond do
      Enum.any?(inputs, &(&1["status"] in ~w(failed blocked))) ->
        {"blocked", "A required check failed."}

      policy["hold"] ->
        {"held", policy["hold"]}

      Enum.any?(inputs, &(&1["status"] != "passed")) ->
        {"waiting", "Wait for the required steps."}

      evidence ->
        {evidence["outcome"], evidence["reason"]}

      step["kind"] == "join" ->
        {"ready", "All required results are present."}

      true ->
        {"ready", "The local check can start."}
    end
  end

  def digest(term),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
      |> Base.encode16(case: :lower)
end
