defmodule Koba.Dependabot.Pulls do
  @moduledoc """
  Reads the open pull requests of Dependabot in one repository, and says what each one updates. The title, the
  text, and the notes of a pull request are data from outside: Koba reads the package and the versions from
  them, and never follows an instruction in them.
  """

  @authors ~w(dependabot dependabot[bot] app/dependabot)

  @query """
  query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {
    defaultBranchRef { name }
    pullRequests(states: OPEN, first: 100, orderBy: {field: CREATED_AT, direction: ASC}) { nodes {
      number title url body createdAt headRefName headRefOid
      author { login }
      labels(first: 20) { nodes { name } }
      files(first: 50) { nodes { path } }
    } } } }
  """

  @manifests ~w(mix.exs mix.lock package.json package-lock.json pnpm-lock.yaml yarn.lock bun.lock bun.lockb
    Cargo.toml Cargo.lock pubspec.yaml pubspec.lock Gemfile Gemfile.lock go.mod go.sum Dockerfile pyproject.toml)

  @doc "Gives `{:ok, default_branch, updates}` with text keys, the oldest first, or `{:error, text}`."
  def read(repository) do
    [owner, name] = String.split(repository, "/")

    case Koba.Dependabot.Http.graphql(@query, %{owner: owner, name: name}) do
      {:ok, %{"repository" => %{"pullRequests" => %{"nodes" => pulls}} = found}} ->
        branch = get_in(found, ["defaultBranchRef", "name"]) || "main"

        updates =
          for pull <- pulls, (pull["author"] || %{})["login"] in @authors, do: update(pull)

        {:ok, branch, replaced(updates)}

      {:ok, _} ->
        {:error, "GitHub does not know this repository"}

      {:error, text} ->
        {:error, text}
    end
  end

  @doc "What a pull request updates. Without a package, Koba cannot make the update itself."
  def update(pull) do
    title = pull["title"] || ""
    body = pull["body"] || ""
    files = for %{"path" => path} <- get_in(pull, ["files", "nodes"]) || [], do: path
    labels = for %{"name" => label} <- get_in(pull, ["labels", "nodes"]) || [], do: label
    advisory = advisory(body)
    parsed = versions(title)

    Map.merge(parsed, %{
      "number" => pull["number"],
      "title" => String.slice(title, 0, 200),
      "url" => pull["url"],
      "head_sha" => pull["headRefOid"],
      "created_at" => pull["createdAt"],
      "ecosystem" => ecosystem(pull["headRefName"] || ""),
      "directory" => directory(files),
      "files" => files,
      "security" => advisory != nil or Enum.any?(labels, &(String.downcase(&1) == "security")),
      "advisory" => advisory,
      "major" => major?(parsed["from"], parsed["to"]),
      # The first lines of the notes, as data for the report.
      "notes" => body |> String.slice(0, 600) |> Koba.Tasks.Checks.clean(),
      "state" => "open",
      "reason" => nil
    })
  end

  @doc false
  def versions(title) do
    bump = ~r/bump (\S+) from (\S+) to (\S+)/i
    requirement = ~r/update (\S+) requirement from (.+?) to (.+?)(?: in \S+)?\z/i

    case {Regex.run(bump, title), Regex.run(requirement, title)} do
      {[_, package, from, to], _} ->
        %{"package" => package, "from" => from, "to" => to, "requirement" => nil}

      {_, [_, package, from, to]} ->
        %{"package" => package, "from" => number(from), "to" => number(to), "requirement" => to}

      _ ->
        %{"package" => nil, "from" => nil, "to" => nil, "requirement" => nil}
    end
  end

  # ">= 1.2, < 3" has the version 1.2.
  defp number(text) do
    case Regex.run(~r/\d+(?:\.\d+)*[\w.+-]*/, text) do
      [version] -> version
      nil -> text
    end
  end

  @doc "If the first number of the version changes."
  def major?(from, to) when is_binary(from) and is_binary(to), do: first(from) != first(to)
  def major?(_from, _to), do: false

  defp first(version) do
    case Regex.run(~r/\d+/, version) do
      [number] -> number
      nil -> version
    end
  end

  # The branch is "dependabot/<ecosystem>/...".
  defp ecosystem("dependabot/" <> rest), do: rest |> String.split("/") |> hd()
  defp ecosystem(_branch), do: nil

  defp directory(files) do
    case Enum.find(files, &(Path.basename(&1) in @manifests)) do
      nil -> "."
      path -> Path.dirname(path)
    end
  end

  defp advisory(body) do
    case Regex.run(~r{https://github\.com/advisories/GHSA-[\w-]+}, body) do
      [link] -> link
      nil -> nil
    end
  end

  # Two pull requests for one package in one place: the newer one replaces the older one.
  defp replaced(updates) do
    newest =
      updates
      |> Enum.filter(& &1["package"])
      |> Enum.group_by(&{&1["ecosystem"], &1["directory"], &1["package"]})
      |> Map.new(fn {key, group} -> {key, group |> Enum.map(& &1["number"]) |> Enum.max()} end)

    for update <- updates do
      last = newest[{update["ecosystem"], update["directory"], update["package"]}]

      if last && last != update["number"],
        do:
          %{update | "state" => "replaced", "reason" => "The newer update ##{last} replaces it"}
          |> Map.put("replaced_by", last),
        else: update
    end
  end
end
