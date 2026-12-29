defmodule Koba.Upkeep.Source do
  @moduledoc """
  Reads what the task of a board needs from GitHub. This module never writes.

  An item is an open issue or an open pull request, as a map with text keys, because a copy of it goes to
  the database.
  """

  alias Koba.Upkeep.{Http, Rules}

  # A ticket has at most 100 labels and 10 assignees, so these lists are complete.
  @common """
  id number title url body state createdAt
  author { login }
  milestone { title }
  labels(first: 100) { nodes { name } }
  assignees(first: 10) { nodes { id login } }
  comments(last: 1) { nodes { createdAt } }
  """

  @board """
  projectItems(first: 20, includeArchived: false) { nodes {
    id project { id }
    fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name updatedAt } }
  } }
  """

  @pull """
  headRefName
  commits(last: 1) { nodes { commit { committedDate } } }
  reviews(last: 1) { nodes { submittedAt } }
  closingIssuesReferences(first: 20) { nodes { number repository { nameWithOwner } } }
  """

  @page "pageInfo { hasNextPage endCursor }"

  @doc "The text of a file of the default branch, or nil when it is not there."
  def file(repository, path) do
    with {:ok, %{^path => text}} <- files(repository, [path]), do: {:ok, text}
  end

  @doc "The same for some files, as a map. A file that is not there has nil."
  def files(repository, paths) do
    fields =
      paths
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {path, index} ->
        "f#{index}: object(expression: #{Jason.encode!("HEAD:" <> path)}) { ... on Blob { text isTruncated } }"
      end)

    query =
      "query BoardFiles($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { #{fields} } }"

    with {:ok, found} <- repository(query, repository) do
      found = for {path, index} <- Enum.with_index(paths), do: {path, found["f#{index}"]}

      case Enum.find(found, &match?({_, %{"isTruncated" => true}}, &1)) do
        {path, _} -> {:error, "#{path} is too long for GitHub"}
        nil -> {:ok, Map.new(found, fn {path, blob} -> {path, blob["text"]} end)}
      end
    end
  end

  @doc "The Markdown files in some folders of the default branch, as paths."
  def documents(repository, folders) do
    fields =
      folders
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {folder, index} ->
        "t#{index}: object(expression: #{Jason.encode!("HEAD:" <> folder)}) { ... on Tree { entries { name type } } }"
      end)

    query =
      "query BoardFolders($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { #{fields} } }"

    with {:ok, found} <- repository(query, repository) do
      {:ok,
       for(
         {folder, index} <- Enum.with_index(folders),
         %{"name" => name, "type" => "blob"} <- (found["t#{index}"] || %{})["entries"] || [],
         String.ends_with?(String.downcase(name), ".md"),
         do: if(folder == "", do: name, else: "#{folder}/#{name}")
       )}
    end
  end

  @doc "The numbers of the open boards that the repository names, the last changed one first."
  def boards(repository) do
    query = """
    query BoardList($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {
      projectsV2(first: 10, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { number closed } } } }
    """

    with {:ok, found} <- repository(query, repository),
         do:
           {:ok,
            for(%{"closed" => false} = board <- found["projectsV2"]["nodes"], do: board["number"])}
  end

  @doc """
  All open items, and the names of GitHub. One failed page is an error for all, because a part of a board
  gives wrong counts.
  """
  def all(repository, rules) do
    with {:ok, names} <- names(repository, rules),
         board = names.board && names.board["id"],
         {:ok, issues} <- items(repository, "issues", board),
         {:ok, pulls} <- items(repository, "pullRequests", board) do
      {:ok,
       Map.merge(names, %{
         repository: repository,
         items: Enum.sort_by(issues ++ pulls, & &1["number"])
       })}
    end
  end

  @doc "The open milestones, the labels, and the board with its statuses, each with its ID on GitHub."
  def names(repository, rules) do
    with {:ok, milestones} <-
           pages(repository, "milestones", "BoardMilestones", "states: OPEN", "id title"),
         {:ok, labels} <- pages(repository, "labels", "BoardLabels", nil, "id name"),
         {:ok, board} <- board(repository, rules["board"]) do
      milestones = for item <- milestones, do: %{"id" => item["id"], "name" => item["title"]}
      {:ok, %{milestones: milestones, labels: labels, board: board}}
    end
  end

  defp items(repository, field, board) do
    more = if field == "pullRequests", do: @pull, else: ""
    fields = @common <> more <> if(board, do: @board, else: "")
    operation = if field == "issues", do: "BoardIssues", else: "BoardPulls"
    order = "states: OPEN, orderBy: {field: CREATED_AT, direction: ASC}"
    kind = if field == "issues", do: "issue", else: "pull"

    with {:ok, nodes} <- pages(repository, field, operation, order, fields),
         do: {:ok, Enum.map(nodes, &load(&1, kind, board))}
  end

  @doc "Reads one item again, also when it is closed. `board` is the ID of the board, or nil."
  def item(id, board) do
    fields = @common <> if(board, do: @board, else: "")

    query = """
    query BoardItem($id: ID!) { node(id: $id) { __typename
      ... on Issue { #{fields} }
      ... on PullRequest { #{fields} #{@pull} } } }
    """

    case Http.read(query, %{id: id}) do
      {:ok, %{"node" => %{"__typename" => type, "id" => _} = node}} ->
        {:ok, load(node, if(type == "Issue", do: "issue", else: "pull"), board)}

      {:ok, _} ->
        {:refused, "GitHub does not have this item any more"}

      error ->
        error
    end
  end

  defp pages(repository, field, operation, arguments, fields) do
    arguments = Enum.join(["first: 50, after: $after" | List.wrap(arguments)], ", ")

    query = """
    query #{operation}($owner: String!, $name: String!, $after: String) {
      repository(owner: $owner, name: $name) { #{field}(#{arguments}) { #{@page} nodes { #{fields} } } } }
    """

    all_pages(repository, field, query, nil, [])
  end

  defp all_pages(repository, field, query, cursor, all) do
    with {:ok, %{^field => page}} <- repository(query, repository, %{after: cursor}) do
      all = all ++ page["nodes"]

      if page["pageInfo"]["hasNextPage"],
        do: all_pages(repository, field, query, page["pageInfo"]["endCursor"], all),
        else: {:ok, all}
    end
  end

  defp board(_repository, nil), do: {:ok, nil}

  defp board(repository, number) do
    [owner, _name] = String.split(repository, "/")

    fields =
      ~s|projectV2(number: $number) { id title closed field(name: "Status") { ... on ProjectV2SingleSelectField { id options { id name } } } }|

    query = """
    query BoardProject($owner: String!, $number: Int!) { repositoryOwner(login: $owner) {
      ... on Organization { #{fields} } ... on User { #{fields} } } }
    """

    case read(query, %{owner: owner, number: number}) do
      {:ok, %{"repositoryOwner" => %{"projectV2" => %{"closed" => true}}}} ->
        {:error, "The board #{number} of #{owner} is closed"}

      {:ok, %{"repositoryOwner" => %{"projectV2" => %{"field" => %{"options" => _}} = board}}} ->
        {:ok,
         %{
           "id" => board["id"],
           "title" => board["title"],
           "field" => board["field"]["id"],
           "options" => board["field"]["options"]
         }}

      {:ok, %{"repositoryOwner" => %{"projectV2" => %{}}}} ->
        {:error, "The board #{number} of #{owner} has no field Status"}

      {:ok, _} ->
        {:error, "GitHub has no board #{number} of #{owner}"}

      error ->
        error
    end
  end

  defp repository(query, repository, variables \\ %{}) do
    [owner, name] = String.split(repository, "/")

    case read(query, Map.merge(variables, %{owner: owner, name: name})) do
      {:ok, %{"repository" => %{} = found}} -> {:ok, found}
      {:ok, _} -> {:error, "GitHub has no repository #{repository}"}
      error -> error
    end
  end

  # For a preview, each error is the same: there is none.
  defp read(query, variables) do
    with {kind, text} when kind != :ok <- Http.read(query, variables), do: {:error, text}
  end

  defp load(node, kind, board) do
    on_board = Enum.find(nodes(node["projectItems"]), &(&1["project"]["id"] == board))
    status = on_board["fieldValueByName"]
    commit = List.first(nodes(node["commits"]))
    review = List.first(nodes(node["reviews"]))
    comment = List.first(nodes(node["comments"]))

    %{
      "id" => node["id"],
      "kind" => kind,
      "number" => node["number"],
      "title" => node["title"],
      "url" => node["url"],
      "body" => node["body"] || "",
      "open" => node["state"] == "OPEN",
      "created_at" => node["createdAt"],
      # GitHub gives no author when the account is gone.
      "author" => node["author"]["login"],
      "milestone" => node["milestone"]["title"],
      "labels" => for(label <- nodes(node["labels"]), do: label["name"]),
      "assignees" => for(user <- nodes(node["assignees"]), do: Map.take(user, ~w(id login))),
      "board_item" => on_board["id"],
      "status" => status["name"],
      "status_at" => status["updatedAt"],
      "commented_at" => latest([comment["createdAt"], review["submittedAt"]]),
      "committed_at" => commit["commit"]["committedDate"],
      "branch" => node["headRefName"],
      "closes" =>
        for(
          issue <- nodes(node["closingIssuesReferences"]),
          do: "#{issue["repository"]["nameWithOwner"]}##{issue["number"]}"
        )
    }
  end

  defp nodes(nil), do: []
  defp nodes(%{"nodes" => nodes}), do: Enum.reject(nodes || [], &is_nil/1)

  # GitHub writes each time in UTC and in the same form.
  defp latest(times), do: times |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)

  @doc "What the database keeps of an item. It has the hash of the text, and not the text."
  def copy(item) do
    hash = :crypto.hash(:sha256, item["body"]) |> Base.encode16(case: :lower)
    item |> Map.drop(~w(body branch closes committed_at)) |> Map.put("text", hash)
  end

  @doc "The value of a field of an item, as a list. A label has only the given one."
  def value(item, "status"), do: List.wrap(item["status"])
  def value(item, "milestone"), do: List.wrap(item["milestone"])
  def value(item, "assignee"), do: item["assignees"] |> Enum.map(& &1["login"]) |> Enum.sort()

  @doc "If the item has this label."
  def label?(item, name), do: Enum.any?(item["labels"], &Rules.same?(&1, name))
end
