defmodule Koba.Api.Pages.Projects do
  @moduledoc """
  The pages Projects, Dependencies, Security, Day, and Settings for `Koba.Api.Pages`, from the same functions
  as the pages. Each function only reads. No answer has a key, and no answer starts an action of the setup.
  """

  alias Koba.Api.Size
  alias Koba.{Computers, Day, Dependencies, Groups, History, Projects, Security, TelemetryMap}
  alias Koba.History.Lease

  def projects(fields) do
    report = Projects.report(missing?: fields["missing"] in ["1", "true"])

    rows =
      for row <- report.rows do
        %{
          repository: row.repository,
          private: row.private?,
          missing: row.missing,
          not_known: row.unknown,
          items:
            for cell <- row.cells do
              %{
                item: cell.item["id"],
                answer: cell.answer,
                source: cell.source,
                checked_at: cell.at,
                detail: cell.detail
              }
            end
        }
      end

    telemetry =
      for project <- TelemetryMap.report(), line <- lines(project) do
        Map.merge(line, %{
          "repository" => project.repository,
          "health_pages" => project.health_pages
        })
      end

    summary = Map.take(report, [:projects, :with_gaps, :missing, :config_error, :read_at])

    {:ok, Map.put(summary, :items, Enum.map(report.items, &Map.take(&1, ~w(id name)))),
     [{"projects", Size.part(rows)}, {"telemetry", Size.part(telemetry)}]}
  end

  # A project without a read has one line that says so.
  defp lines(%{lines: [], error: error}), do: [%{"part" => nil, "not_known" => error}]
  defp lines(%{lines: lines}), do: lines

  def dependencies(fields) do
    report = scoped(Dependencies.report(), fields["repository"])

    lines =
      for entry <- report,
          {list, kind} <- [{entry.needs, "needs"}, {entry.needed_by, "needed_by"}],
          line <- list do
        Map.merge(line, %{"of" => entry.repository, "list" => kind})
      end

    packages =
      for entry <- report, lock <- entry.packages, do: Map.put(lock, "of", entry.repository)

    problems = Enum.filter(lines, &(&1["state"] in ["broken", "old"]))

    {:ok, %{repositories: length(report), problems: length(problems)},
     [
       {"lines", Size.part(lines)},
       {"problems", Size.part(problems)},
       {"packages", Size.part(packages)}
     ]}
  end

  def security(fields) do
    report = scoped(Security.report(), fields["repository"])

    findings =
      for entry <- report, finding <- entry.findings do
        Map.take(finding, [
          :repository,
          :ecosystem,
          :package,
          :version,
          :file,
          :advisory,
          :ids,
          :summary,
          :severity,
          :malicious,
          :exploited,
          :fixed,
          :sources,
          :url,
          :first_at,
          :last_at
        ])
      end

    reads =
      for entry <- report, read <- entry.reads do
        Map.take(read, [:repository, :source, :tried_at, :good_at, :error, :checked, :left_out])
      end

    not_checked =
      for entry <- report,
          lock <- entry.not_checked,
          do: Map.put(lock, "repository", entry.repository)

    {:ok,
     %{
       repositories: length(report),
       findings: length(findings),
       last_good_read_of_osv: Security.last_good(),
       says:
         "No finding means: no known problem in the sources read at this time. It never means secure."
     },
     [
       {"findings", Size.part(findings)},
       {"reads", Size.part(reads)},
       {"not_checked", Size.part(not_checked)}
     ]}
  end

  defp scoped(report, nil), do: report

  defp scoped(report, repository),
    do: Enum.filter(report, &(String.downcase(&1.repository) == String.downcase(repository)))

  def day(_fields) do
    report = Day.report()
    destination = Day.destination()

    decisions =
      for decision <- report.decisions do
        %{
          repository: decision.run.repository,
          number: decision.run.number,
          title: decision.run.title,
          question: decision.text,
          recommended: decision.recommended,
          why: decision.why,
          priority: decision.priority,
          asked_at: decision.asked_at
        }
      end

    shipped =
      Enum.map(
        report.shipped,
        &Map.take(&1, [:repository, :number, :title, :at, :summary, :made])
      )

    not_proven =
      Enum.map(
        report.not_proven,
        &Map.take(&1, [:repository, :number, :title, :open, :unchecked])
      )

    demos =
      for demo <- report.demos do
        Map.merge(Map.take(demo, [:kind, :label, :href]), %{
          repository: demo.run.repository,
          number: demo.run.number
        })
      end

    {:ok,
     %{
       at: report.at,
       more_decisions_wait: report.more,
       message: Day.message(report),
       message_goes_out: destination.on?,
       last_message: destination.sent
     },
     [
       {"decisions", Size.part(decisions)},
       {"shipped", Size.part(shipped)},
       {"demos", Size.part(demos)},
       {"not_proven", Size.part(not_proven)}
     ]}
  end

  def settings(_fields) do
    connected = Computers.Connections.list()

    computers =
      for computer <- Computers.list() do
        %{
          id: computer.id,
          name: computer.name,
          connected: computer.id in connected,
          clones: computer.state && length(computer.state.clones)
        }
      end

    groups = Enum.map(Groups.all(), &Map.take(&1, [:id, :name, :repositories]))
    history = for {table, count} <- Enum.sort(History.counts()), do: %{table: table, rows: count}

    {:ok,
     %{
       schedule: Lease.state().text,
       schedule_place: Lease.setting().place,
       invites: "not available"
     },
     [
       {"computers", Size.part(computers)},
       {"groups", Size.part(groups)},
       {"history", Size.part(history)}
     ]}
  end
end
