defmodule Koba.Delivery.Targets.LocalChecks do
  @moduledoc "Build local candidate evidence from the fixed K65 profile, never from a delivery claim."

  alias Koba.Delivery.Targets.Policy
  alias Koba.Workflow
  alias Koba.Workflow.Local

  @checks ~w(diff format criteria)

  def read(policy) do
    if Policy.valid?(policy) do
      with {:ok, inputs} <- Local.capture(),
           plan = Local.plan(inputs),
           :ok <- match_source(policy, plan),
           {:ok, snapshot} <- Workflow.read(plan["id"]),
           :ok <- Local.verify(snapshot) do
        candidate(policy, snapshot)
      end
    else
      {:error, :invalid_policy}
    end
  end

  defp match_source(policy, plan) do
    repo = policy["repository"]

    cond do
      repo != plan["issue"]["repo"] -> {:error, :wrong_repository}
      policy["revision"] != plan["tree"][repo] -> {:error, :stale_policy}
      not Enum.all?(policy["checks"], &(&1 in @checks)) -> {:error, :missing_check}
      true -> :ok
    end
  end

  defp candidate(policy, snapshot) do
    selected =
      for step <- snapshot["steps"], step["id"] in policy["checks"], into: %{} do
        {step["id"], step["evidence"]}
      end

    if snapshot["profile"] == "koba" and snapshot["status"] == "passed" and
         map_size(selected) == length(policy["checks"]) and
         Enum.all?(selected, fn {_id, evidence} ->
           evidence["environment"] == "local" and evidence["outcome"] == "passed" and
             evidence["source"] == policy["revision"] and evidence["repo"] == policy["repository"]
         end) do
      {:ok,
       %{
         "source" => "local",
         "status" => "candidate",
         "repository" => policy["repository"],
         "revision" => policy["revision"],
         "workflow" => snapshot["id"],
         "plan_revision" => snapshot["revision"],
         "checks" => selected
       }}
    else
      {:error, :missing_check}
    end
  end
end
