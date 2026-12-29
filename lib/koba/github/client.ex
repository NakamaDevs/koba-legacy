defmodule Koba.GitHub.Client do
  @moduledoc """
  Reads GitHub with fixed GraphQL queries.

  This module has no function that writes (K1-AC3). GraphQL sends a read as a
  POST request, so the method alone does not show that a request is a read.
  """

  alias Koba.Tickets.Issue

  require Logger

  @board """
  projectItems(first: 1) {
    nodes {
      fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name updatedAt } }
      priority: fieldValueByName(name: "Priority") { ... on ProjectV2ItemFieldSingleSelectValue { name } }
      fieldValues(first: 30) {
        nodes {
          ... on ProjectV2ItemFieldIterationValue { title startDate duration }
          ... on ProjectV2ItemFieldDateValue { date field { ... on ProjectV2Field { name } } }
        }
      }
      project {
        status: field(name: "Status") { ... on ProjectV2SingleSelectField { options { name } } }
        fields(first: 50) {
          nodes { ... on ProjectV2IterationField { configuration { iterations { title startDate duration } } } }
        }
      }
    }
  }
  """

  @query """
  query($owner: String!, $name: String!, $after: String) {
    repository(owner: $owner, name: $name) {
      refs(refPrefix: "refs/tags/", first: 100, orderBy: {field: TAG_COMMIT_DATE, direction: DESC}) {
        nodes { name }
      }
      issues(first: 50, after: $after, states: OPEN, orderBy: {field: CREATED_AT, direction: ASC}) {
        pageInfo { hasNextPage endCursor }
        nodes {
          number title url createdAt updatedAt body
          milestone { dueOn }
          issueType { name }
          labels(first: 20) { nodes { name } }
          assignees(first: 10) { nodes { isViewer } }
          #{@board}
          comments(last: 10) { nodes { body url createdAt } }
        }
      }
    }
  }
  """

  # For a token that has no access to project boards.
  @query_without_board String.replace(@query, @board, "")

  @issue_query """
  query($owner: String!, $name: String!, $number: Int!) {
    repository(owner: $owner, name: $name) {
      issue(number: $number) {
        title url body comments(last: 10) { nodes { body author { login } } }
      }
    }
  }
  """

  @closed_query """
  query($owner: String!, $name: String!, $after: String) {
    repository(owner: $owner, name: $name) {
      issues(first: 100, after: $after, states: CLOSED, orderBy: {field: CREATED_AT, direction: ASC}) {
        pageInfo { hasNextPage endCursor }
        nodes { number title url closedAt }
      }
    }
  }
  """

  # GitHub answers 502 when one page has the history of 100 repositories.
  @repositories_query """
  query($owner: String!, $after: String, $since: GitTimestamp!) {
    repositoryOwner(login: $owner) {
      repositories(first: 25, after: $after, ownerAffiliations: OWNER, orderBy: {field: PUSHED_AT, direction: DESC}) {
        pageInfo { hasNextPage endCursor }
        nodes {
          nameWithOwner url isArchived pushedAt
          issues(states: OPEN) { totalCount }
          pullRequests(states: OPEN) { totalCount }
          defaultBranchRef { target { ... on Commit { history(since: $since) { totalCount } } } }
        }
      }
    }
  }
  """

  # The newest change is first, so a read can stop at the time of the last read.
  @pulls_query """
  query($owner: String!, $name: String!, $after: String, $states: [PullRequestState!], $open: Boolean!) {
    repository(owner: $owner, name: $name) {
      pullRequests(first: 50, after: $after, states: $states, orderBy: {field: UPDATED_AT, direction: DESC}) {
        pageInfo { hasNextPage endCursor }
        nodes {
          number title url isDraft headRefName baseRefName updatedAt mergedAt
          headRefOid isCrossRepository mergeCommit { oid }
          closingIssuesReferences(first: 10) { nodes { number repository { nameWithOwner } } }
          mergeable @include(if: $open)
          reviewDecision @include(if: $open)
          commits(last: 1) @include(if: $open) { nodes { commit { statusCheckRollup { state } } } }
        }
      }
    }
  }
  """

  @statuses_query """
  query($owner: String!, $name: String!) {
    repository(owner: $owner, name: $name) {
      projectsV2(first: 10) {
        nodes { field(name: "Status") { ... on ProjectV2SingleSelectField { options { name } } } }
      }
    }
  }
  """

  @doc "One issue: its title, its text, its address, and its last comments."
  def issue(repository, number, options \\ []) do
    [owner, name] = String.split(repository, "/")
    variables = %{owner: owner, name: name, number: number}

    case post(request(options), @issue_query, variables, "repository") do
      {:ok, %{"issue" => %{} = issue}} ->
        comments =
          for comment <- issue["comments"]["nodes"],
              do: %{author: comment["author"]["login"], body: comment["body"]}

        {:ok,
         %{title: issue["title"], url: issue["url"], body: issue["body"], comments: comments}}

      {:ok, _} ->
        {:error, :not_found}

      error ->
        error
    end
  end

  @doc "The names of the statuses on the boards of a repository."
  @spec statuses(String.t(), keyword()) :: {:ok, [String.t()]} | {:error, term()}
  def statuses(repository, options \\ []) do
    [owner, name] = String.split(repository, "/")
    variables = %{owner: owner, name: name}

    with {:ok, found} <-
           post(request(options), @statuses_query, variables, "repository", &refused_boards/2) do
      {:ok,
       for(
         %{"field" => %{"options" => options}} <- found["projectsV2"]["nodes"],
         %{"name" => name} <- options,
         uniq: true,
         do: name
       )}
    end
  end

  @spec read(String.t(), keyword()) ::
          {:ok, %{issues: [Issue.t()], tags: [String.t()]}} | {:error, term()}
  def read(repository, options \\ []) do
    [owner, name] = String.split(repository, "/")
    request = request(options)
    variables = %{owner: owner, name: name, after: nil}

    case pages(request, @query, variables, []) do
      {:ok, %{issues: issues}} = result ->
        refused = Enum.count(issues, &(&1.cycle["why"] == "no_access"))

        if refused > 0 do
          Logger.warning(
            "#{repository}: the GitHub token cannot read the project board of #{refused} tickets, so their status is not known"
          )
        end

        result

      {:error, {:graphql, messages}} = error ->
        # A classic token gets no data at all.
        if Enum.any?(messages, &(&1 =~ "read:project")),
          do: read_without_board(request, repository, variables),
          else: error

      error ->
        error
    end
  end

  # The board gives only the status, so the tickets must load without it.
  defp read_without_board(request, repository, variables) do
    with {:ok, %{issues: issues}} = result <- pages(request, @query_without_board, variables, []) do
      if issues != [] do
        Logger.warning(
          "#{repository}: the GitHub token has no read:project scope, so the board status is not known"
        )
      end

      result
    end
  end

  @doc "The closed issues of a repository."
  @spec closed(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def closed(repository, options \\ []) do
    [owner, name] = String.split(repository, "/")
    closed_pages(request(options), %{owner: owner, name: name, after: nil}, [])
  end

  defp closed_pages(request, variables, all) do
    with {:ok, %{"issues" => page}} <- post(request, @closed_query, variables, "repository") do
      all =
        all ++
          for node <- page["nodes"] do
            node |> Map.take(~w(number title url)) |> Map.put("closed_at", node["closedAt"])
          end

      if page["pageInfo"]["hasNextPage"],
        do: closed_pages(request, %{variables | after: page["pageInfo"]["endCursor"]}, all),
        else: {:ok, all}
    end
  end

  @doc "All open pull requests, and the merged ones with a change after `since`."
  @spec pulls(String.t(), DateTime.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def pulls(repository, since, options \\ []) do
    [owner, name] = String.split(repository, "/")
    request = request(options)
    variables = %{owner: owner, name: name, after: nil}

    with {:ok, open} <-
           pull_pages(request, Map.merge(variables, %{states: ["OPEN"], open: true}), nil, []),
         {:ok, merged} <-
           pull_pages(
             request,
             Map.merge(variables, %{states: ["MERGED"], open: false}),
             since,
             []
           ),
         do: {:ok, open ++ merged}
  end

  defp pull_pages(request, variables, since, all) do
    with {:ok, %{"pullRequests" => page}} <-
           request |> post(@pulls_query, variables, "repository", &refused_checks/2) do
      new =
        Enum.take_while(page["nodes"], &(!since or DateTime.after?(time(&1["updatedAt"]), since)))

      all = all ++ Enum.map(new, &pull/1)

      if page["pageInfo"]["hasNextPage"] and length(new) == length(page["nodes"]),
        do: pull_pages(request, %{variables | after: page["pageInfo"]["endCursor"]}, since, all),
        else: {:ok, all}
    end
  end

  defp pull(node) do
    commit = List.first(node["commits"]["nodes"] || [])

    %{
      "number" => node["number"],
      "title" => node["title"],
      "url" => node["url"],
      "draft" => node["isDraft"],
      "branch" => node["headRefName"],
      "base" => node["baseRefName"],
      "head" => node["headRefOid"],
      "fork" => node["isCrossRepository"],
      "merge_commit" => node["mergeCommit"]["oid"],
      "updated_at" => node["updatedAt"],
      "merged_at" => node["mergedAt"],
      "conflict" => node["mergeable"] == "CONFLICTING",
      "review" => node["reviewDecision"],
      "checks" => if(node["checks_refused"], do: "NOT_KNOWN", else: checks(commit)),
      "closes" =>
        for(
          issue <- node["closingIssuesReferences"]["nodes"],
          do: "#{issue["repository"]["nameWithOwner"]}##{issue["number"]}"
        )
    }
  end

  defp checks(commit), do: commit["commit"]["statusCheckRollup"]["state"]

  # A token of a server can have no right to read the checks. GitHub then gives all other fields, and an
  # error for each pull request. Each other error stays an error.
  defp refused_checks(errors, %{"repository" => %{"pullRequests" => %{"nodes" => nodes}}} = data) do
    refused =
      for %{
            "type" => "FORBIDDEN",
            "path" => ["repository", "pullRequests", "nodes", index | path]
          } <-
            errors,
          List.last(path) == "statusCheckRollup",
          do: index

    if length(refused) == length(errors) do
      nodes =
        for {node, index} <- Enum.with_index(nodes),
            do: Map.put(node, "checks_refused", index in refused)

      {:ok, put_in(data, ["repository", "pullRequests", "nodes"], nodes)}
    end
  end

  defp refused_checks(_errors, _data), do: nil

  # A fine-grained token can read the tickets and not their board. GitHub then gives the tickets, and an
  # error for each one. Without the field, `cycle/1` says that the board is not known.
  defp refused_items(errors, %{"repository" => %{"issues" => %{"nodes" => nodes}}} = data) do
    refused =
      for %{
            "type" => "FORBIDDEN",
            "path" => ["repository", "issues", "nodes", index, "projectItems" | _]
          } <- errors,
          do: index

    if length(refused) == length(errors) do
      nodes =
        for {node, index} <- Enum.with_index(nodes),
            do: if(index in refused, do: Map.delete(node, "projectItems"), else: node)

      {:ok, put_in(data, ["repository", "issues", "nodes"], nodes)}
    end
  end

  defp refused_items(_errors, _data), do: nil

  # The boards that GitHub allows. When it refuses all of them, this is an error.
  defp refused_boards(errors, %{"repository" => %{"projectsV2" => %{"nodes" => nodes}}} = data) do
    refused? =
      &match?(%{"type" => "FORBIDDEN", "path" => ["repository", "projectsV2", "nodes" | _]}, &1)

    if Enum.all?(errors, refused?) and Enum.any?(nodes), do: {:ok, data}
  end

  defp refused_boards(_errors, _data), do: nil

  @doc "The counts of all repositories of an owner. The commits cover 30 days."
  @spec repositories(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def repositories(owner, options \\ []) do
    since = DateTime.utc_now(:second) |> DateTime.add(-30, :day) |> DateTime.to_iso8601()
    repository_pages(request(options), %{owner: owner, after: nil, since: since}, [])
  end

  defp repository_pages(request, variables, all) do
    with {:ok, %{"repositories" => page}} <-
           post(request, @repositories_query, variables, "repositoryOwner") do
      all = all ++ Enum.map(page["nodes"], &counts/1)

      if page["pageInfo"]["hasNextPage"],
        do: repository_pages(request, %{variables | after: page["pageInfo"]["endCursor"]}, all),
        else: {:ok, all}
    end
  end

  defp counts(node) do
    %{
      "repository" => node["nameWithOwner"],
      "url" => node["url"],
      "archived" => node["isArchived"],
      "pushed_at" => node["pushedAt"],
      "issues" => node["issues"]["totalCount"],
      "pulls" => node["pullRequests"]["totalCount"],
      "commits" => node["defaultBranchRef"]["target"]["history"]["totalCount"] || 0
    }
  end

  defp request(options) do
    {token, options} = Keyword.pop_lazy(options, :token, &Koba.GitHub.Token.read/0)

    if token do
      Req.new(
        [
          url: "https://api.github.com/graphql",
          auth: {:bearer, token},
          user_agent: "koba",
          receive_timeout: 20_000,
          # Each request is a read, so a second try is safe although it is a POST.
          retry: :transient
        ] ++ options
      )
    else
      :no_token
    end
  end

  defp pages(request, query, variables, issues) do
    with {:ok, repository} <- post(request, query, variables, "repository", &refused_items/2) do
      page = repository["issues"]
      issues = issues ++ Enum.map(page["nodes"], &issue/1)

      if page["pageInfo"]["hasNextPage"],
        do: pages(request, query, %{variables | after: page["pageInfo"]["endCursor"]}, issues),
        else: {:ok, %{issues: issues, tags: Enum.map(repository["refs"]["nodes"], & &1["name"])}}
    end
  end

  # `partial` gets the errors and the data of an answer that has both. It gives the data to use, or nil.
  defp post(request, query, variables, field, partial \\ fn _errors, _data -> nil end)

  defp post(:no_token, _query, _variables, _field, _partial),
    do: {:error, "This server has no GITHUB_TOKEN, so it cannot read GitHub"}

  defp post(request, query, variables, field, partial) do
    case Req.post(request, json: %{query: query, variables: variables}) do
      {:ok, %{status: 200, body: %{"errors" => errors} = body}} ->
        case partial.(errors, body["data"]) do
          {:ok, %{^field => found}} -> {:ok, found}
          nil -> {:error, {:graphql, Enum.map(errors, & &1["message"])}}
        end

      {:ok, %{status: 200, body: %{"data" => %{^field => %{} = found}}}} ->
        {:ok, found}

      {:ok, %{status: status}} ->
        {:error, {:http, status}}

      {:error, error} ->
        {:error, {:request, Exception.message(error)}}
    end
  end

  defp issue(node) do
    {board_status, board_status_at} = board_status(node["projectItems"])

    %Issue{
      number: node["number"],
      title: node["title"],
      url: node["url"],
      created_at: time(node["createdAt"]),
      body: node["body"],
      type: node["issueType"]["name"],
      labels: Enum.map(node["labels"]["nodes"], & &1["name"]),
      board_status: board_status,
      board_status_at: board_status_at,
      assigned: assigned(node["assignees"]["nodes"] || []),
      priority: priority(node["projectItems"]["nodes"]),
      cycle: cycle(node["projectItems"]),
      due: due(node),
      updated_at: node["updatedAt"] && time(node["updatedAt"]),
      comments:
        for comment <- node["comments"]["nodes"] do
          %{body: comment["body"], url: comment["url"], created_at: time(comment["createdAt"])}
        end
    }
  end

  # GitHub says only if it is the person of the token. Koba keeps no name.
  defp assigned([]), do: :nobody
  defp assigned(nodes), do: if(Enum.any?(nodes, & &1["isViewer"]), do: :me, else: :other)

  @priorities %{
    "urgent" => 1,
    "p0" => 1,
    "high" => 2,
    "p1" => 2,
    "medium" => 3,
    "p2" => 3,
    "low" => 4,
    "p3" => 4
  }

  defp priority([%{"priority" => %{"name" => name}} | _]), do: @priorities[String.downcase(name)]
  defp priority(_), do: nil

  # The statuses of a board that are not work of now. See `Koba.Cycle` and K47.
  @not_planned ["backlog", "needs spec", "done"]

  defp cycle(nil), do: %{"source" => nil, "why" => "no_access"}

  defp cycle(%{"nodes" => [%{} = item | _]}) do
    iterations =
      for %{"configuration" => %{"iterations" => all}} <- item["project"]["fields"]["nodes"] || [],
          iteration <- all,
          do: iteration

    own = Enum.find(item["fieldValues"]["nodes"] || [], & &1["startDate"])

    case Enum.find(iterations, &today?/1) do
      nil ->
        planned = %{"source" => "status", "current" => planned?(item)}
        if iterations == [], do: planned, else: Map.put(planned, "why", "iteration_gap")

      now ->
        %{
          "source" => "iteration",
          "name" => now["title"],
          "start" => now["startDate"],
          "end" => Date.to_iso8601(last_day(now)),
          "current" => own != nil and today?(own),
          "own" => own["title"]
        }
    end
  end

  defp cycle(_no_item), do: %{"source" => nil, "why" => "no_board"}

  defp today?(iteration) do
    today = NaiveDateTime.local_now() |> NaiveDateTime.to_date()

    Date.compare(Date.from_iso8601!(iteration["startDate"]), today) != :gt and
      Date.compare(last_day(iteration), today) != :lt
  end

  defp last_day(iteration),
    do: iteration["startDate"] |> Date.from_iso8601!() |> Date.add(iteration["duration"] - 1)

  # A column before "Todo" is also not planned.
  defp planned?(%{"fieldValueByName" => %{"name" => name}} = item) do
    columns = for option <- item["project"]["status"]["options"] || [], do: small(option["name"])
    before = if "todo" in columns, do: Enum.take_while(columns, &(&1 != "todo")), else: []
    small(name) not in (@not_planned ++ before)
  end

  defp planned?(_no_status), do: false

  @date_fields ["target date", "due date", "due", "deadline", "end date"]

  # The date of the board, and then the one of the milestone.
  defp due(node) do
    item = List.first(node["projectItems"]["nodes"] || [])

    dates =
      for %{"date" => date, "field" => %{"name" => name}} <- item["fieldValues"]["nodes"] || [],
          into: %{},
          do: {small(name), date}

    milestone = node["milestone"]["dueOn"]
    Enum.find_value(@date_fields, &dates[&1]) || (milestone && String.slice(milestone, 0, 10))
  end

  defp small(name), do: String.downcase(name)

  defp board_status(%{
         "nodes" => [%{"fieldValueByName" => %{"name" => name, "updatedAt" => at}} | _]
       }),
       do: {name, time(at)}

  defp board_status(_), do: {nil, nil}

  defp time(text) do
    {:ok, time, 0} = DateTime.from_iso8601(text)
    time
  end
end
