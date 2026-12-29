defmodule Koba.TelemetryMap do
  @moduledoc """
  What Koba can know about a project when it runs: for each part, the errors, the logs, the metrics, the
  traces, a health check, and where they go. "None" is a valid entry. This is the first step of issue 51: a
  table from the files of the repositories. Koba installs nothing, and sends nothing.

  A part is a folder with a package file. A line is a map with text keys, because it goes to the database.
  """

  alias Koba.Projects.{Files, Scan}
  alias Koba.Workspace

  @manifests ~w(mix.exs package.json pubspec.yaml Cargo.toml Gemfile go.mod pyproject.toml
    requirements.txt Package.swift)
  @skip ~w(node_modules deps vendor _build .dart_tool Pods build dist target test tests example examples)
  # The most parts of one repository.
  @most 40

  # A word in a package file, and what it gives.
  @signs [
    {"errors",
     ~r/sentry|bugsnag|honeybadger|rollbar|appsignal|crashlytics|glitchtip|bugsink|error_tracker/i},
    {"logs",
     ~r/logger_json|logger_file_backend|\bpino\b|winston|\bbunyan\b|\blogging:|\blogger:|\bslog\b|tracing-subscriber|\bzap\b|structlog|loguru|swift-log/i},
    {"metrics",
     ~r/telemetry_metrics|prom_ex|prometheus|statsd|opentelemetry[\w-]*metric|datadog|appsignal/i},
    {"traces", ~r/opentelemetry|open_telemetry|\botel\b|tracing-opentelemetry|appsignal|datadog/i}
  ]

  @columns ~w(errors logs metrics traces health destination)
  def columns, do: @columns

  @doc "The lines of the parts of one repository, from its files."
  def read(folder, ref, paths) do
    parts =
      for path <- paths,
          Path.basename(path) in @manifests,
          not Enum.any?(Path.split(Path.dirname(path)), &(&1 in @skip)),
          do: path

    workflows? = Enum.any?(paths, &Files.fits?(&1, ".github/workflows/*"))
    compose? = Enum.any?(paths, &(Path.basename(&1) =~ ~r/\A(docker-)?compose[\w.-]*\.ya?ml\z/))
    health = health(folder, ref)

    lines =
      for path <- parts |> Enum.sort_by(&{length(Path.split(&1)), &1}) |> Enum.take(@most) do
        text = Files.read(folder, ref, path) || ""
        found = for {column, sign} <- @signs, into: %{}, do: {column, names(text, sign)}
        part = Path.dirname(path)

        %{
          "part" => part,
          "file" => path,
          "errors" => found["errors"],
          "logs" => logs(Path.basename(path), found["logs"]),
          "metrics" => found["metrics"],
          "traces" => found["traces"],
          "health" =>
            for(
              {file, _} <- health,
              part == "." or String.starts_with?(file, part <> "/"),
              uniq: true,
              do: file
            )
            |> Enum.take(3),
          "destination" => destination(found)
        }
      end

    # A repository without a package file still has one line.
    lines =
      if lines == [],
        do: [Map.merge(Map.from_keys(@columns, []), %{"part" => ".", "file" => nil})],
        else: lines

    sources =
      if(workflows?, do: ["Failed runs of GitHub Actions"], else: []) ++
        if(compose?, do: ["Logs of the containers"], else: [])

    Enum.map(lines, &Map.put(&1, "sources", sources))
  end

  # The words that matched, as the file has them.
  defp names(text, sign) do
    for [word | _] <- Regex.scan(~r/[@\w\/.-]*(?:#{sign.source})[\w\/.-]*/i, text), uniq: true do
      String.trim(word, ".")
    end
    |> Enum.take(4)
  end

  # Each Elixir application has the Logger.
  defp logs("mix.exs", found), do: Enum.uniq(["Logger" | found])
  defp logs(_file, found), do: found

  defp destination(found) do
    errors = Enum.join(found["errors"], " ")
    other = Enum.join(found["traces"] ++ found["metrics"], " ")

    for {text, sign, name} <- [
          {errors, ~r/sentry|glitchtip|bugsink/i, "A server with the interface of Sentry"},
          {errors, ~r/crashlytics/i, "Firebase Crashlytics"},
          {errors <> other, ~r/appsignal/i, "AppSignal"},
          {errors <> other, ~r/datadog/i, "Datadog"},
          {other, ~r/opentelemetry|open_telemetry|otel/i, "An OpenTelemetry collector"},
          {other, ~r/prom_ex|prometheus/i, "A Prometheus server reads it"}
        ],
        text =~ sign,
        do: name
  end

  defp health(folder, ref) do
    Files.grep(
      folder,
      ref,
      ~S<["'/](healthz?|health_check|healthcheck|livez|readyz)["'/ ]>,
      ~w[:(exclude)*.md :(exclude)**/node_modules/** :(exclude)**/test/**]
    )
  end

  @doc """
  One entry for each project of `koba.json` and each repository that Koba read, with its lines. A project
  without a read has one line that says "not known". The health pages of `koba.json` are in each entry.
  """
  def report do
    config = Workspace.config()
    scans = Scan.by_name()
    listed = Enum.map(config["repositories"], & &1["repository"])
    read = for {_, scan} <- scans, do: scan.repository
    names = Enum.uniq_by(listed ++ read, &String.downcase/1)

    for name <- Enum.sort_by(names, &String.downcase/1) do
      scan = scans[String.downcase(name)]
      entry = Koba.Config.find(config, name) || %{}

      %{
        repository: name,
        health_pages: entry["health"] || [],
        read_at: scan && scan.read_at,
        commit: scan && scan.commit,
        error:
          if(scan,
            do: scan.error,
            else: "Koba has no read of the files. The repository needs a clone on this computer."
          ),
        lines: if(scan, do: scan.telemetry, else: [])
      }
    end
  end
end
