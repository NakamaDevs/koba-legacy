defmodule Koba.Security do
  @moduledoc """
  The known vulnerabilities of the packages of each repository. See issue 89.

  The sources: OSV for the lock files that `Koba.Projects.Scan` read, the list of CISA, and the Dependabot
  alerts of GitHub when the token can read them. The same advisory from two sources is one line, by its CVE
  or GHSA number.

  The page can say "no known problem in the sources read at this time", and never "secure". A source that
  does not answer keeps its last good time, and its lines stay. Only the ecosystem, the name, and the version
  of a public package go to a public service. The name of a private package, and the name of a repository,
  never do.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Notices, Repo}
  alias Koba.Projects.Scan
  alias Koba.Security.{Finding, Osv, Read}

  @topic "security"
  @serious ~w(critical high)

  # The names of the ecosystems of GitHub, as OSV writes them.
  @ecosystems %{
    "npm" => "npm",
    "pip" => "PyPI",
    "rubygems" => "RubyGems",
    "mix" => "Hex",
    "erlang" => "Hex",
    "pub" => "Pub",
    "rust" => "crates.io",
    "cargo" => "crates.io",
    "go" => "Go",
    "composer" => "Packagist"
  }

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :security_read)

  ## Read the pages

  @doc """
  One entry for each repository that Koba read: the open findings with the most serious first, the lock files
  that no source can check, the packages that Koba left out of the requests, and the last read of each source.
  """
  def report do
    findings =
      Repo.all(from f in Finding, where: f.state == "open")
      |> Enum.group_by(&String.downcase(&1.repository))

    reads = Repo.all(Read) |> Enum.group_by(&String.downcase(&1.repository))

    for scan <- Scan.all() do
      key = String.downcase(scan.repository)

      %{
        repository: scan.repository,
        commit: scan.commit,
        scanned_at: scan.read_at,
        error: scan.error,
        findings: Enum.sort_by(findings[key] || [], &{rank(&1), &1.package, &1.advisory}),
        locks: scan.locks,
        not_checked: Enum.filter(scan.locks, & &1["error"]),
        private: Enum.count(scan.packages, &(&1["public"] != true)),
        packages: length(scan.packages),
        reads: Enum.sort_by(reads[key] || [], & &1.source)
      }
    end
  end

  defp rank(finding) do
    {not finding.malicious, not finding.exploited,
     Enum.find_index(~w(critical high medium low unknown), &(&1 == finding.severity)) || 9}
  end

  @doc "The time of the oldest good read of OSV, or nil when one repository has none."
  def last_good do
    times = Repo.all(from r in Read, where: r.source == "osv", select: r.good_at)
    if times != [] and Enum.all?(times), do: Enum.min(times, DateTime)
  end

  ## Read the sources

  @doc "Reads OSV, CISA, and Dependabot for all repositories of the last scan. Gives a text for the log."
  def read(scans \\ Scan.all()) do
    scans = Enum.reject(scans, & &1.error)
    now = DateTime.utc_now(:second)
    new = osv(scans, now) ++ dependabot(scans, now)

    for finding <- new,
        finding.malicious or finding.exploited or finding.severity in @serious,
        do: Notices.security(finding)

    broadcast()
    {:ok, "#{length(new)} new findings in #{length(scans)} repositories"}
  end

  defp osv(scans, now) do
    packages = Enum.flat_map(scans, & &1.packages)

    with {:ok, found} <- Osv.advisories(packages) do
      # Without this list, the findings are still right.
      exploited =
        case Osv.exploited() do
          {:ok, set} -> set
          _ -> MapSet.new()
        end

      Enum.flat_map(scans, fn scan ->
        lines =
          for package <- scan.packages,
              package["public"] == true,
              advisory <- found[{package["ecosystem"], package["name"], package["version"]}] || [] do
            Map.merge(advisory, %{
              ecosystem: package["ecosystem"],
              package: package["name"],
              version: package["version"],
              file: package["file"],
              exploited: Enum.any?(advisory.ids, &(&1 in exploited))
            })
          end

        left_out = Enum.count(scan.packages, &(&1["public"] != true))
        good(scan.repository, "osv", now, length(scan.packages) - left_out, left_out)

        save(
          scan.repository,
          "osv",
          Enum.uniq_by(lines, &{&1.ecosystem, &1.package, &1.version, &1.advisory}),
          now
        )
      end)
    else
      {:error, reason} ->
        for scan <- scans, do: failed(scan.repository, "osv", now, text(reason))
        []
    end
  end

  # An alert has no version, so it takes the version of the lock file when the package is there.
  defp dependabot(scans, now) do
    Enum.flat_map(scans, fn scan ->
      case alerts(scan.repository) do
        {:ok, alerts} ->
          lines =
            for alert <- alerts do
              advisory = alert["security_advisory"] || %{}
              package = get_in(alert, ["dependency", "package"]) || %{}
              ecosystem = @ecosystems[package["ecosystem"]] || package["ecosystem"] || "unknown"
              ids = Enum.filter([advisory["cve_id"], advisory["ghsa_id"]], & &1)

              known =
                Enum.find(
                  scan.packages,
                  &(&1["ecosystem"] == ecosystem and &1["name"] == package["name"])
                )

              %{
                advisory: Osv.canonical(ids ++ ["GitHub alert #{alert["number"]}"]),
                ids: Enum.sort(ids),
                summary: advisory["summary"] && String.slice(advisory["summary"], 0, 300),
                severity: severity(advisory["severity"]),
                malicious: false,
                exploited: false,
                fixed:
                  get_in(alert, ["security_vulnerability", "first_patched_version", "identifier"]),
                url: alert["html_url"],
                ecosystem: ecosystem,
                package: package["name"] || "unknown",
                version: (known && known["version"]) || "",
                file: get_in(alert, ["dependency", "manifest_path"])
              }
            end

          good(scan.repository, "dependabot", now, length(alerts), 0)
          save(scan.repository, "dependabot", lines, now)

        {:error, reason} ->
          failed(scan.repository, "dependabot", now, reason)
          []
      end
    end)
  end

  defp severity("moderate"), do: "medium"
  defp severity(level) when level in ~w(critical high medium low), do: level
  defp severity(_level), do: "unknown"

  # The token must have the right to read the alerts. Without it, the page says "not known".
  defp alerts(repository) do
    case Koba.GitHub.Token.read() do
      nil -> {:error, "Koba has no token for GitHub."}
      token -> alerts(repository, token)
    end
  rescue
    error -> {:error, Exception.message(error) |> String.slice(0, 200)}
  end

  defp alerts(repository, token) do
    [
      url: Koba.Outside.url(:github_rest) <> "/repos/#{repository}/dependabot/alerts",
      params: [state: "open", per_page: 100],
      auth: {:bearer, token},
      headers: [accept: "application/vnd.github+json"],
      user_agent: "koba",
      receive_timeout: 20_000,
      retry: :transient
    ]
    |> Keyword.merge(Application.get_env(:koba, :security_options, []))
    |> Koba.Outside.new()
    |> Req.request()
    |> case do
      {:ok, %{status: 200, body: alerts}} when is_list(alerts) ->
        {:ok, alerts}

      {:ok, %{status: status}} when status in [401, 403] ->
        {:error, "The token cannot read the Dependabot alerts (HTTP #{status})."}

      {:ok, %{status: 404}} ->
        {:error,
         "GitHub has no alerts for this repository, or the token cannot see them (HTTP 404)."}

      {:ok, %{status: status}} ->
        {:error, "GitHub answered with HTTP #{status}."}

      {:error, error} ->
        {:error, Exception.message(error)}
    end
  end

  ## Save

  # Gives the findings that are new. A finding that this source does not have any more loses this source,
  # and it is gone when no source has it.
  defp save(repository, source, lines, now) do
    old = Repo.all(from f in Finding, where: f.repository == ^repository)
    seen = MapSet.new(lines, &{&1.package, &1.advisory})

    for finding <- old,
        source in finding.sources,
        {finding.package, finding.advisory} not in seen do
      sources = finding.sources -- [source]
      change(finding, sources: sources, state: if(sources == [], do: "gone", else: "open"))
    end

    Enum.flat_map(lines, fn line ->
      same = Enum.filter(old, &(&1.package == line.package and &1.advisory == line.advisory))
      exact = Enum.find(same, &(&1.version == line.version))

      cond do
        # An alert without a version is the same line as the finding of the lock file.
        source == "dependabot" and same != [] ->
          for finding <- same, do: change(finding, merged(finding, source, line, now))
          []

        exact ->
          change(exact, merged(exact, source, line, now))
          []

        true ->
          finding =
            Finding
            |> struct!(
              Map.merge(line, %{
                repository: repository,
                sources: [source],
                first_at: now,
                last_at: now
              })
            )
            |> Repo.insert!(on_conflict: :nothing)

          if finding.id, do: [finding], else: []
      end
    end)
  end

  defp merged(finding, source, line, now) do
    [
      sources: Enum.sort(Enum.uniq([source | finding.sources])),
      ids: Enum.sort(Enum.uniq(finding.ids ++ line.ids)),
      state: "open",
      last_at: now,
      fixed: finding.fixed || line.fixed,
      summary: finding.summary || line.summary,
      severity: if(finding.severity == "unknown", do: line.severity, else: finding.severity),
      exploited: finding.exploited or line.exploited
    ]
  end

  defp change(finding, changes), do: finding |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp good(repository, source, now, checked, left_out) do
    Repo.insert!(
      %Read{
        repository: repository,
        source: source,
        tried_at: now,
        good_at: now,
        checked: checked,
        left_out: left_out
      },
      on_conflict: {:replace, [:tried_at, :good_at, :error, :checked, :left_out]},
      conflict_target: [:source, :repository]
    )
  end

  # The last good time stays.
  defp failed(repository, source, now, reason) do
    Repo.insert!(%Read{repository: repository, source: source, tried_at: now, error: reason},
      on_conflict: {:replace, [:tried_at, :error]},
      conflict_target: [:source, :repository]
    )
  end

  defp text(reason) when is_binary(reason), do: reason
  defp text(reason), do: inspect(reason)
end
