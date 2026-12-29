defmodule Koba.Trackers do
  @moduledoc "Brings the tickets of GitHub and Linear together for each repository."

  alias Koba.{Config, Linear, Trusted}

  @doc """
  All open Linear issues of the workspace, for each repository. One read serves all.

  A ticket number in a branch or a folder also counts, when no project has the issue.
  """
  def linear(config, work) do
    projects = projects(config)

    numbers =
      for {_name, tickets} <- work, {"" <> number, _} <- tickets, number =~ "-", do: number

    linear = config["linear"]
    key = key(config)

    with {:ok, found} <- Linear.Client.open(Enum.uniq(projects), linear, key),
         known = Enum.flat_map(found, &[&1.issue.number | &1.issue.aliases]),
         {:ok, more} <- Linear.Client.numbered(Enum.uniq(numbers) -- known, linear, key),
         do: {:ok, assign(found ++ more, config, work)}
  end

  @doc """
  The open Linear issues that have no project of the file. When the file does not use Linear, there
  is no read.
  """
  def unplaced(config, read \\ &Linear.Client.elsewhere/3) do
    linear = config["linear"]
    projects = projects(config)

    if projects != [] or linear["teams"] != [] or linear["workspace"],
      do: read.(Enum.uniq(projects), linear, key(config)),
      else: {:ok, []}
  end

  defp projects(config) do
    for entry <- config["repositories"], project <- entry["linear_projects"], do: project["id"]
  end

  @doc "The closed Linear issues with these numbers."
  def closed([], _config), do: {:ok, []}
  def closed(numbers, config), do: Linear.Client.closed(numbers, key(config))

  @doc "The text of one ticket: its title, address, body, and last comments."
  def ticket(repository, number, config) do
    with {:ok, ticket} <- ticket_text(repository, number, config) do
      {kept, omitted} = Trusted.comments(ticket.comments, Trusted.list(config, repository))
      {:ok, %{ticket | comments: kept} |> Map.put(:omitted, omitted)}
    end
  end

  # All comments, each with its account. Only `ticket/3` gives them to a reader, after the filter.
  defp ticket_text(repository, number, config) do
    if number =~ ~r/\A\d+\z/ do
      Koba.GitHub.Client.issue(repository, String.to_integer(number))
    else
      case Linear.Client.numbered([number], config["linear"], key(config)) do
        {:ok, [%{issue: issue} | _]} ->
          comments = Enum.map(issue.comments, &Map.take(&1, [:author, :kind, :body]))

          {:ok,
           %{
             title: issue.title,
             url: issue.url,
             body: issue.body,
             author: issue.author,
             author_kind: issue.author_kind,
             comments: comments
           }}

        {:ok, []} ->
          {:error, :not_found}

        error ->
          error
      end
    end
  end

  @doc """
  One ticket in any state: `%{issue:, tags:, closed_at:}`, where `closed_at` is nil for an open one. Koba reads no
  other repository. A ticket of Linear must belong to this repository.
  """
  def one(repository, number, config) do
    if number =~ ~r/\A\d+\z/ do
      if Config.github_issues?(config, repository) do
        with {:ok, %{issue: issue} = found} <-
               Koba.GitHub.Client.one(repository, String.to_integer(number)) do
          own = Config.statuses(config, repository)
          status = own[issue.board_status] || issue.board_status
          issue = Trusted.filter(%{issue | board_status: status}, config, repository)
          {:ok, %{found | issue: issue}}
        end
      else
        {:error, :not_found}
      end
    else
      linear_one(repository, number, config)
    end
  end

  defp linear_one(repository, number, config) do
    name = String.downcase(repository)

    with {:ok, %{issue: issue} = found} <-
           Linear.Client.one(number, config["linear"], key(config)) do
      here = assign([found], config, Koba.Workspace.local_work())[name]
      known? = match?({:ok, _}, Koba.Observer.ticket(repository, issue.number))

      cond do
        here ->
          {:ok,
           %{
             issue: Trusted.filter(hd(here), config, repository),
             tags: [],
             closed_at: found.closed_at
           }}

        known? ->
          {:ok,
           %{
             issue: Trusted.filter(issue, config, repository),
             tags: [],
             closed_at: found.closed_at
           }}

        true ->
          {:error, "#{number} belongs to another repository"}
      end
    end
  end

  @doc """
  Gives each issue to its repositories. When a project has more than one, local
  work and linked pull requests decide, and then the order in the file.
  """
  def assign(found, config, work) do
    owners =
      for entry <- config["repositories"], project <- entry["linear_projects"], reduce: %{} do
        all ->
          name = String.downcase(entry["repository"])
          Map.update(all, project["id"], [name], &(&1 ++ [name]))
      end

    pairs =
      for %{issue: issue, project: project, pulls: pulls} = item <- found,
          name <-
            repositories(owners[project] || Map.keys(work), issue, pulls, work, owners[project]) do
        own = Config.statuses(config, name)[item[:status]]
        {name, if(own, do: %{issue | board_status: own}, else: issue)}
      end

    Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))
  end

  defp repositories([name], _issue, _pulls, _work, [name]), do: [name]

  defp repositories(names, issue, pulls, work, owners) do
    numbers = [issue.number | issue.aliases]

    case Enum.filter(names, &(&1 in pulls or Enum.any?(numbers, fn n -> work[&1][n] end))) do
      [] -> Enum.take(owners || [], 1)
      active -> active
    end
  end

  @doc """
  The tickets of one repository, and its release tags. `linear` is the result of `linear/2`.
  """
  def read(repository, config, linear, github \\ &Koba.GitHub.Client.read/1) do
    with {:ok, found} <- linear_issues(repository, config, linear),
         {:ok, %{issues: issues, tags: tags}} <- github.(repository) do
      issues = if Config.github_issues?(config, repository), do: issues, else: []
      own = Config.statuses(config, repository)

      issues =
        for issue <- issues,
            do: %{issue | board_status: own[issue.board_status] || issue.board_status}

      # One filter for each reader: the rules for the state of a ticket get only the texts of trusted accounts.
      {:ok,
       %{issues: Enum.map(issues ++ found, &Trusted.filter(&1, config, repository)), tags: tags}}
    end
  end

  # An error must not look like "no tickets". A missing key is not an error of a
  # read: the page says it, and the GitHub issues still load.
  defp linear_issues(repository, config, linear) do
    case linear do
      {:ok, issues} -> {:ok, issues[String.downcase(repository)] || []}
      {:error, :no_linear_key} -> {:ok, []}
      error -> if uses_linear?(repository, config), do: error, else: {:ok, []}
    end
  end

  # A repository of the file with no GitHub issues can have tickets by number only.
  defp uses_linear?(repository, config) do
    Config.linear_projects(config, repository) != [] or
      not Config.github_issues?(config, repository)
  end

  @doc "Whether the file has Linear projects and there is no key to read them."
  def key_missing?(config) do
    Enum.any?(config["repositories"], &(&1["linear_projects"] != [])) and key(config)[:key] == nil
  end

  defp key(config), do: [key: Linear.Client.key(config["linear"]["workspace"])]
end
