defmodule Koba.Delivery.Outcome do
  @moduledoc "Recorded ticket results for Work, ticket detail and MCP. Reading never advances a step."
  alias Koba.Delivery.Targets

  @failures ~w(failed returned base changes_needed)
  @target ~w(id kind version published_version status reason missing attempt verification
    recorded_at working_version working_verification working_receipt working_at earlier_review)

  def for_ticket(ticket, attempts) do
    last = Enum.find(attempts, &(!&1.old))

    recovered =
      last && last.kind != "fix" && last.state == "done" &&
        Enum.any?(
          attempts,
          &(&1.run_id == last.run_id and &1.step == last.step and
              &1.kind == last.kind and &1.state in @failures and &1.attempt < last.attempt)
        )

    %{
      last: last && Map.take(last, [:id, :run_id, :summary, :state, :name]),
      recovered: recovered,
      workflow: workflow(ticket),
      targets: targets(ticket)
    }
  end

  defp targets(ticket) do
    result =
      case Targets.read(ticket.repository, ticket.number) do
        {:error, :stale_policy} -> Targets.superseded(ticket.repository, ticket.number)
        response -> response
      end

    case result do
      {:ok, report} ->
        for row <- report["destinations"], row["required"] do
          row = row |> Map.take(@target) |> Map.put("candidate_version", report["version"])
          if report["source"] == "synthetic", do: Map.put(row, "source", "synthetic"), else: row
        end

      {:error, :not_found} ->
        []

      {:error, _} ->
        :invalid
    end
  end

  defp workflow(ticket) do
    result =
      case Koba.Workflow.observed(ticket.repository, ticket.number) do
        {:error, :not_found} -> Koba.Workflow.read(ticket.repository, ticket.number)
        response -> response
      end

    case result do
      {:ok, plan} ->
        steps =
          for step <- plan["steps"],
              do: Map.take(step, ~w(id needs status attempt reason wake_at))

        %{steps: steps, status: plan["status"], local: plan["profile"] in ~w(koba runner)}

      _ ->
        nil
    end
  end
end
