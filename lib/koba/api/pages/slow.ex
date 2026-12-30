defmodule Koba.Api.Pages.Slow do
  @moduledoc "What a program reads of the page Slow delivery (#54). See `Koba.Delivery.Slow`."

  alias Koba.Api.Size
  alias Koba.Delivery.Slow

  def read(fields) do
    report = Slow.report(repository: fields["repository"])

    summary = %{
      weeks: report.weeks,
      runs: report.runs,
      findings: length(report.findings),
      unreliable_tests: length(report.unreliable),
      rule: "A proposal never removes a check, a test, or an approval."
    }

    {:ok, summary,
     [
       {"findings",
        Size.part(report.findings, fn finding ->
          Map.take(finding, ~w(key kind repository title numbers cause correction saves_a_week)a)
        end)},
       {"projects", Size.part(report.projects, &project/1)},
       {"unreliable", Size.part(report.unreliable)}
     ]}
  end

  defp project(project) do
    %{
      repository: project.repository,
      runs: project.runs,
      ended: project.finished,
      middle_seconds: project.middle || "no data",
      slowest_seconds: project.slowest || "no data",
      steps: Enum.take(project.steps, 20),
      waited_for_a_person_seconds: project.waited || "no data",
      repeated_checks: Enum.take(project.repeated, 20),
      failed_and_passed_without_a_change: Enum.take(project.second_try, 20),
      corrections_seconds: project.corrections || "no data",
      small_steps_on_a_large_model: project.small_on_large || "no data",
      cost_in_usd: project.cost,
      use: project.use
    }
  end
end
