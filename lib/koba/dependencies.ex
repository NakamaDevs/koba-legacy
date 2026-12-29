defmodule Koba.Dependencies do
  @moduledoc """
  What each repository needs, and what needs it. The lines come from `Koba.Dependencies.Scanner`, and from
  `related` in `koba.json`, which a person wrote. See issue 46.

  A dependency outside the repository is a line to another repository of the owner, to a service of another
  company, or to a tool. All packages of one lock file are one line with a number.
  """

  alias Koba.Projects.Scan
  alias Koba.Workspace

  # What the owner must know about a dependency outside the repository. Without them, the line has a gap.
  @facts [
    {"why", "why we need it"},
    {"data", "which data goes there"},
    {"owner", "who owns it"},
    {"when_it_stops", "what a user sees when it stops"},
    {"how_we_notice", "how we would notice"}
  ]

  def facts, do: @facts

  @doc """
  One entry for each repository that Koba read or that the file names: `needs`, `needed_by`, `packages`, and
  `problems`. `needs` has the lines to the outside first.
  """
  def report do
    config = Workspace.config()
    scans = Scan.all()

    scanned =
      for scan <- scans do
        lines = Enum.reject(scan.dependencies, &(&1["kind"] in ["provides", "package"]))

        {scan.repository,
         %{
           needs: lines,
           packages: Enum.filter(scan.dependencies, &(&1["kind"] == "package")),
           provides: Enum.filter(scan.dependencies, &(&1["kind"] == "provides")),
           commit: scan.commit,
           read_at: scan.read_at,
           error: scan.error
         }}
      end

    listed =
      for entry <- config["repositories"], other <- entry["related"] do
        {entry["repository"],
         %{
           "kind" => "repository",
           "name" => other["repository"],
           "repository" => other["repository"],
           "how" => "named",
           "file" => "koba.json",
           "why" => other["why"],
           "state" => "ok"
         }}
      end

    empty = %{needs: [], packages: [], provides: [], commit: nil, read_at: nil, error: nil}

    by_name =
      Enum.reduce(listed, Map.new(scanned), fn {name, line}, all ->
        key = Enum.find(Map.keys(all), name, &same?(&1, name))
        entry = Map.get(all, key, empty)

        # A line of the code for the same repository says the same thing with its file.
        if Enum.any?(
             entry.needs,
             &(&1["repository"] && same?(&1["repository"], line["repository"]))
           ),
           do: Map.put(all, key, entry),
           else: Map.put(all, key, %{entry | needs: entry.needs ++ [line]})
      end)

    for {name, entry} <- Enum.sort_by(by_name, &String.downcase(elem(&1, 0))) do
      needed_by =
        for {other, %{needs: needs}} <- by_name,
            line <- needs,
            line["repository"],
            same?(line["repository"], name),
            do: Map.put(line, "from", other)

      needs = Enum.sort_by(entry.needs, &{order(&1["kind"]), String.downcase(&1["name"])})

      Map.merge(entry, %{
        repository: name,
        needs: Enum.map(needs, &Map.put(&1, "gaps", gaps(&1))),
        needed_by: Enum.sort_by(needed_by, & &1["from"]),
        problems: for(line <- needs ++ needed_by, line["state"] in ["broken", "old"], do: line)
      })
    end
  end

  @doc "The lines between repositories and services, for the map: `%{from, to, kind, why}`. Packages are not here."
  def edges(report \\ report()) do
    for entry <- report, line <- entry.needs, line["kind"] in ["repository", "service"] do
      to =
        if line["kind"] == "repository", do: line["repository"], else: "service: " <> line["name"]

      why = line["why"] || line["problem"] || (line["file"] && "Found in #{line["file"]}")
      %{from: entry.repository, to: to, kind: :needs, why: why}
    end
  end

  # A found line has no words of a person, so each fact is a gap.
  defp gaps(%{"kind" => kind} = line) when kind in ["repository", "service", "tool"],
    do: for({field, text} <- @facts, line[field] in [nil, ""], do: text)

  defp gaps(_line), do: []

  defp order("repository"), do: 0
  defp order("service"), do: 1
  defp order("tool"), do: 2
  defp order(_kind), do: 3

  defp same?(one, two), do: String.downcase(one) == String.downcase(two)
end
