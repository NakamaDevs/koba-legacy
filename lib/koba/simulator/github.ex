defmodule Koba.Simulator.Github do
  @moduledoc """
  The simulated GitHub: GraphQL, and the REST paths that Koba and the script `gh` of the pilot use. It has the
  repositories of `Koba.Simulator.World`. The tags and the commits come from the local Git server of the pilot
  when there is one, so a push or a release of a run shows here.

  A GraphQL answer has all that the simulator knows about a thing, and Koba reads the fields of its query.
  """

  alias Koba.Simulator.{Graphql, World}

  @open ~w(queued in_progress waiting requested pending)

  ## GraphQL

  @doc "Answers one GraphQL request. Gives the status and the body."
  def graphql(%{"query" => query} = body) when is_binary(query) do
    variables = body["variables"] || %{}
    fields = Graphql.fields(query, variables)

    {data, errors} =
      World.get_and_update(fn state ->
        {data, errors, state} =
          Enum.reduce(fields, {%{}, [], state}, fn field, {data, errors, state} ->
            case resolve(field, query, variables, state) do
              {:ok, value, state} -> {Map.put(data, field.key, value), errors, state}
              {:error, error, state} -> {Map.put(data, field.key, nil), errors ++ [error], state}
            end
          end)

        {{data, errors}, state}
      end)

    if Enum.any?(errors, &(&1["type"] == "SIMULATOR")), do: World.unknown("GitHub", query)
    if Graphql.mutation?(query), do: World.tell()

    cond do
      fields == [] ->
        World.unknown("GitHub", query)
        {200, %{"errors" => [gap("an operation without a field")]}}

      errors == [] ->
        {200, %{"data" => data}}

      true ->
        {200, %{"data" => data, "errors" => errors}}
    end
  end

  def graphql(_body), do: {400, %{"message" => "The body has no query"}}

  defp gap(what),
    do: %{"type" => "SIMULATOR", "message" => "The simulator of GitHub does not know #{what}"}

  defp missing(what, path),
    do: %{"type" => "NOT_FOUND", "path" => path, "message" => "Could not resolve to #{what}"}

  # Reads

  defp resolve(%{name: "repository", arguments: arguments, key: key}, query, variables, state) do
    name = "#{arguments["owner"]}/#{arguments["name"]}"

    case repository(state, name) do
      nil -> {:error, missing("a Repository with the name '#{name}'.", [key]), state}
      repository -> {:ok, repository_node(state, repository, query, variables), state}
    end
  end

  defp resolve(%{name: name, arguments: arguments, key: key}, query, variables, state)
       when name in ~w(repositoryOwner organization user) do
    login = arguments["login"]
    known? = Enum.any?(repositories(state), &(owner(&1) == String.downcase(to_string(login))))

    if known? or is_map_key(state["users"], login),
      do: {:ok, owner_node(state, login, query, variables), state},
      else: {:error, missing("a User with the login of '#{login}'.", [key]), state}
  end

  defp resolve(%{name: "viewer"}, _query, _variables, state),
    do: {:ok, user(state, state["viewer"]), state}

  defp resolve(%{name: "rateLimit"}, _query, _variables, state),
    do:
      {:ok, %{"limit" => 5000, "remaining" => 4999, "cost" => 1, "resetAt" => World.ago(-0.04)},
       state}

  defp resolve(%{name: "node", arguments: %{"id" => id}}, query, variables, state),
    do: {:ok, node(state, id, query, variables), state}

  defp resolve(%{name: "nodes", arguments: %{"ids" => ids}}, query, variables, state),
    do: {:ok, Enum.map(List.wrap(ids), &node(state, &1, query, variables)), state}

  # Writes

  defp resolve(%{name: "addProjectV2ItemById", arguments: arguments}, _q, _v, state) do
    with %{} = board <- board(state, arguments["projectId"]),
         {name, thing} <- thing(state, arguments["contentId"]) do
      item = (thing["board"] || %{})["item"] || "PVTI_#{String.trim_leading(thing["id"], "I_")}"

      on =
        Map.merge(
          %{"status" => nil, "status_at" => nil, "priority" => nil},
          thing["board"] || %{}
        )

      on = Map.merge(on, %{"project" => board["id"], "item" => item})

      state =
        state
        |> change(name, thing["id"], &Map.put(&1, "board", on))
        |> World.record("GitHub", "Add to the board", "#{name}##{thing["number"]}", %{
          "board" => board["title"]
        })

      {:ok, %{"item" => %{"id" => item}}, state}
    else
      _ -> {:error, missing("a node with these global ids", ["addProjectV2ItemById"]), state}
    end
  end

  # The text of the field Release.
  defp resolve(
         %{name: "updateProjectV2ItemFieldValue", arguments: %{"text" => text} = arguments},
         _q,
         _v,
         state
       ) do
    case item(state, arguments["itemId"]) do
      {name, thing} ->
        state =
          state
          |> change(
            name,
            thing["id"],
            &Map.put(&1, "board", Map.put(thing["board"], "release", text))
          )
          |> World.record("GitHub", "Set the release", "#{name}##{thing["number"]}", %{
            "release" => text
          })

        {:ok, %{"projectV2Item" => %{"id" => arguments["itemId"]}}, state}

      nil ->
        {:error, missing("this item", ["updateProjectV2ItemFieldValue"]), state}
    end
  end

  defp resolve(%{name: "updateProjectV2ItemFieldValue", arguments: arguments}, _q, _v, state) do
    option = arguments["singleSelectOptionId"]

    with %{} = board <- board(state, arguments["projectId"]),
         %{"name" => status} <- Enum.find(board["statuses"], &(&1["id"] == option)),
         {name, thing} <- item(state, arguments["itemId"]) do
      on = Map.merge(thing["board"], %{"status" => status, "status_at" => World.now()})

      state =
        state
        |> change(name, thing["id"], &Map.put(&1, "board", on))
        |> World.record("GitHub", "Set the status", "#{name}##{thing["number"]}", %{
          "status" => status
        })

      {:ok, %{"projectV2Item" => %{"id" => arguments["itemId"]}}, state}
    else
      _ ->
        {:error,
         missing("this item, this board, or this option", ["updateProjectV2ItemFieldValue"]),
         state}
    end
  end

  defp resolve(%{name: "clearProjectV2ItemFieldValue", arguments: arguments}, _q, _v, state) do
    case item(state, arguments["itemId"]) do
      {name, thing} ->
        on = Map.merge(thing["board"], %{"status" => nil, "status_at" => World.now()})

        state =
          state
          |> change(name, thing["id"], &Map.put(&1, "board", on))
          |> World.record("GitHub", "Clear the status", "#{name}##{thing["number"]}")

        {:ok, %{"projectV2Item" => %{"id" => arguments["itemId"]}}, state}

      nil ->
        {:error, missing("this item", ["clearProjectV2ItemFieldValue"]), state}
    end
  end

  defp resolve(%{name: name, arguments: arguments}, _q, _v, state)
       when name in ~w(updateIssue updatePullRequest) do
    id = arguments["id"] || arguments["pullRequestId"]

    case thing(state, id) do
      {repository, thing} ->
        fields =
          for {given, kept} <- [{"title", "title"}, {"body", "body"}, {"state", "state"}],
              is_map_key(arguments, given),
              into: %{},
              do: {kept, arguments[given]}

        milestone =
          if is_map_key(arguments, "milestoneId") do
            found =
              Enum.find(
                repository(state, repository)["milestones"],
                &(&1["id"] == arguments["milestoneId"])
              )

            %{"milestone" => found && found["title"]}
          else
            %{}
          end

        fields = Map.merge(fields, milestone)

        state =
          state
          |> change(repository, id, &Map.merge(&1, fields))
          |> World.record("GitHub", "Change", "#{repository}##{thing["number"]}", fields)

        key = if name == "updateIssue", do: "issue", else: "pullRequest"
        {:ok, %{key => %{"id" => id}, "clientMutationId" => nil}, state}

      nil ->
        {:error, missing("a node with the global id of '#{id}'", [name]), state}
    end
  end

  defp resolve(%{name: name, arguments: arguments}, _q, _v, state)
       when name in ~w(addLabelsToLabelable removeLabelsFromLabelable) do
    with {repository, thing} <- thing(state, arguments["labelableId"]) do
      known = repository(state, repository)["labels"]
      names = for id <- List.wrap(arguments["labelIds"]), l <- known, l["id"] == id, do: l["name"]

      labels =
        if name == "addLabelsToLabelable",
          do: Enum.uniq(thing["labels"] ++ names),
          else: thing["labels"] -- names

      action = if name == "addLabelsToLabelable", do: "Add labels", else: "Remove labels"

      state =
        state
        |> change(repository, thing["id"], &Map.put(&1, "labels", labels))
        |> World.record("GitHub", action, "#{repository}##{thing["number"]}", %{"labels" => names})

      {:ok, %{"clientMutationId" => nil, "labelable" => %{"id" => thing["id"]}}, state}
    else
      _ -> {:error, missing("a node with this global id", [name]), state}
    end
  end

  defp resolve(%{name: name, arguments: arguments}, _q, _v, state)
       when name in ~w(addAssigneesToAssignable removeAssigneesFromAssignable) do
    with {repository, thing} <- thing(state, arguments["assignableId"]) do
      names = for "U_" <> login <- List.wrap(arguments["assigneeIds"]), do: login

      assignees =
        if name == "addAssigneesToAssignable",
          do: Enum.uniq(thing["assignees"] ++ names),
          else: thing["assignees"] -- names

      action = if name == "addAssigneesToAssignable", do: "Assign", else: "Remove the assignee"

      state =
        state
        |> change(repository, thing["id"], &Map.put(&1, "assignees", assignees))
        |> World.record("GitHub", action, "#{repository}##{thing["number"]}", %{
          "accounts" => names
        })

      {:ok, %{"clientMutationId" => nil, "assignable" => %{"id" => thing["id"]}}, state}
    else
      _ -> {:error, missing("a node with this global id", [name]), state}
    end
  end

  defp resolve(%{name: "addComment", arguments: arguments}, _q, _v, state) do
    case thing(state, arguments["subjectId"]) do
      {repository, thing} ->
        {comment, state} = comment(state, repository, thing, arguments["body"])
        {:ok, %{"commentEdge" => %{"node" => comment_node(repository, thing, comment)}}, state}

      nil ->
        {:error, missing("a node with this global id", ["addComment"]), state}
    end
  end

  defp resolve(%{name: name, arguments: arguments}, _q, _v, state)
       when name in ~w(closeIssue reopenIssue closePullRequest) do
    id = arguments["issueId"] || arguments["pullRequestId"]

    case thing(state, id) do
      {repository, thing} ->
        fields =
          if name == "reopenIssue",
            do: %{"state" => "OPEN", "closed_at" => nil},
            else: %{"state" => "CLOSED", "closed_at" => World.now()}

        action = if name == "reopenIssue", do: "Open again", else: "Close"

        state =
          state
          |> change(repository, id, &Map.merge(&1, fields))
          |> World.record("GitHub", action, "#{repository}##{thing["number"]}", %{
            "reason" => arguments["stateReason"]
          })

        key = if thing["kind"] == "Issue", do: "issue", else: "pullRequest"
        {:ok, %{key => %{"id" => id, "state" => fields["state"]}}, state}

      nil ->
        {:error, missing("a node with the global id of '#{id}'", [name]), state}
    end
  end

  defp resolve(%{name: "createIssue", arguments: arguments}, _q, _v, state) do
    case Enum.find(repositories(state), &(&1["id"] == arguments["repositoryId"])) do
      nil ->
        {:error, missing("a Repository with this id", ["createIssue"]), state}

      repository ->
        {issue, state} = new_issue(state, repository["name"], arguments)
        {:ok, %{"issue" => issue_node(state, repository, issue)}, state}
    end
  end

  defp resolve(%{name: name}, _query, _variables, state),
    do: {:error, gap("the field #{name}"), state}

  ## The nodes of GraphQL

  defp repository_node(state, repository, query, variables) do
    name = repository["name"]
    [_owner, short] = String.split(name, "/")
    git = git_facts(repository, query)
    number = variables["number"]
    issues = repository["issues"]
    pulls = repository["pulls"]
    one = fn list -> Enum.find(list, &(&1["number"] == number)) end

    %{
      "__typename" => "Repository",
      "id" => repository["id"],
      "name" => short,
      "nameWithOwner" => name,
      "owner" => %{"login" => hd(String.split(name, "/"))},
      "url" => "https://github.com/#{name}",
      "description" => repository["description"],
      "isPrivate" => repository["private"],
      "isArchived" => repository["archived"],
      "viewerPermission" => "ADMIN",
      "pushedAt" => git[:pushed_at] || repository["pushed_at"],
      "mergeCommitAllowed" => true,
      "squashMergeAllowed" => true,
      "defaultBranchRef" => %{
        "name" => repository["default_branch"],
        "target" => %{
          "oid" => git[:head],
          "committedDate" => git[:pushed_at] || repository["pushed_at"],
          "history" => %{"totalCount" => git[:commits] || 0}
        }
      },
      "refs" => %{"nodes" => tags(repository, git), "pageInfo" => last_page()},
      "issues" =>
        page(
          for(
            i <- filter(issues, "issues", query, variables),
            do: issue_node(state, repository, i)
          )
        ),
      "pullRequests" =>
        page(
          for(
            p <- filter(pulls, "pullRequests", query, variables),
            do: pull_node(state, repository, p)
          )
        ),
      "issue" => with(%{} = issue <- one.(issues), do: issue_node(state, repository, issue)),
      "pullRequest" => with(%{} = pull <- one.(pulls), do: pull_node(state, repository, pull)),
      "issueOrPullRequest" =>
        case {one.(issues), one.(pulls)} do
          {%{} = issue, _} -> issue_node(state, repository, issue)
          {nil, %{} = pull} -> pull_node(state, repository, pull)
          _ -> nil
        end,
      "projectsV2" => %{
        "nodes" =>
          for(
            b <- state["github"]["boards"],
            String.downcase(name) in b["repositories"],
            do: board_node(b)
          ),
        "pageInfo" => last_page()
      },
      "milestones" =>
        page(
          for m <- repository["milestones"],
              m["state"] == "OPEN" or not (query =~ ~r/milestones\([^)]*OPEN/) do
            %{
              "id" => m["id"],
              "title" => m["title"],
              "dueOn" => m["due_on"],
              "state" => m["state"]
            }
          end
        ),
      "labels" => page(repository["labels"]),
      "releases" => page(releases(repository, git)),
      "latestRelease" => List.first(releases(repository, git)),
      "vulnerabilityAlerts" => page([]),
      "object" => nil
    }
    |> Map.merge(objects(repository, query))
  end

  # The states are in the text of the query, or in a variable.
  defp filter(things, field, query, variables) do
    states =
      case Regex.run(~r/\b#{field}\(([^)]*)\)/, query) do
        [_, arguments] ->
          case Regex.run(~r/states:\s*(\$\w+|\[?[A-Z, ]+\]?)/, arguments) do
            [_, "$" <> name] -> List.wrap(variables[name])
            [_, text] -> Regex.scan(~r/[A-Z]+/, text) |> List.flatten()
            nil -> []
          end

        nil ->
          []
      end

    if states == [], do: things, else: Enum.filter(things, &(&1["state"] in states))
  end

  # `f0: object(expression: "HEAD:path") { ... on Blob }` and the same for a folder.
  defp objects(repository, query) do
    for [_, key, expression] <-
          Regex.scan(~r/(\w+)\s*:\s*object\(expression:\s*("(?:[^"\\]|\\.)*")\)/, query),
        into: %{} do
      path = expression |> Jason.decode!() |> String.replace(~r/\A[^:]*:/, "")
      {key, object(repository, path)}
    end
  end

  defp object(repository, path) do
    seed = repository["files"][path]
    remote = remote(repository)

    cond do
      seed ->
        %{
          "__typename" => "Blob",
          "text" => seed,
          "isTruncated" => false,
          "byteSize" => byte_size(seed)
        }

      remote == nil ->
        nil

      true ->
        branch = repository["default_branch"]

        case git(remote, ["cat-file", "-t", "#{branch}:#{path}"]) do
          {"blob", 0} ->
            {text, 0} = git(remote, ["show", "#{branch}:#{path}"], false)

            %{
              "__typename" => "Blob",
              "text" => text,
              "isTruncated" => false,
              "byteSize" => byte_size(text)
            }

          {"tree", 0} ->
            {lines, 0} = git(remote, ["ls-tree", "#{branch}:#{path}"])

            entries =
              for line <- String.split(lines, "\n", trim: true),
                  [_mode, type, _oid, name] <- [String.split(line, ~r/\s+/, parts: 4)],
                  do: %{"name" => name, "type" => type, "path" => Path.join(path, name)}

            %{"__typename" => "Tree", "entries" => entries}

          _ ->
            nil
        end
    end
  end

  defp owner_node(state, login, query, variables) do
    small = String.downcase(to_string(login))
    own = Enum.filter(repositories(state), &(owner(&1) == small))
    boards = Enum.filter(state["github"]["boards"], &(String.downcase(&1["owner"]) == small))
    board = Enum.find(boards, &(&1["number"] == variables["number"]))

    %{
      "__typename" => if(own == [], do: "User", else: "Organization"),
      "id" => "O_#{small}",
      "login" => login,
      "repositories" => page(Enum.map(own, &repository_node(state, &1, query, variables))),
      "projectV2" => board && board_node(board),
      "projectsV2" => page(Enum.map(boards, &board_node/1))
    }
  end

  defp board_node(board) do
    field = %{
      "__typename" => "ProjectV2SingleSelectField",
      "id" => board["field"],
      "name" => "Status",
      "options" => board["statuses"]
    }

    %{
      "__typename" => "ProjectV2",
      "id" => board["id"],
      "number" => board["number"],
      "title" => board["title"],
      "closed" => board["closed"],
      "url" => "https://github.com/orgs/#{board["owner"]}/projects/#{board["number"]}",
      "field" => field,
      "status" => field,
      "release" => %{
        "__typename" => "ProjectV2Field",
        "id" => release_field(board),
        "name" => "Release",
        "dataType" => "TEXT"
      },
      "fields" => %{"nodes" => [field]}
    }
  end

  defp release_field(board), do: "PVTF_release_#{board["number"]}"

  defp items(state, thing) do
    with %{"project" => id} = on <- thing["board"],
         %{} = board <- board(state, id) do
      status =
        on["status"] &&
          %{
            "name" => on["status"],
            "updatedAt" => on["status_at"],
            "optionId" => World.option(on["status"])
          }

      [
        %{
          "id" => on["item"],
          "isArchived" => false,
          "fieldValueByName" => status,
          "status" => status,
          "priority" => on["priority"] && %{"name" => on["priority"]},
          "release" => on["release"] && %{"text" => on["release"]},
          "fieldValues" => %{"nodes" => []},
          "project" => board_node(board)
        }
      ]
    else
      _ -> []
    end
  end

  defp common(state, repository, thing) do
    name = repository["name"]
    slug = World.slug(name)
    kind = if thing["kind"] == "Issue", do: "issues", else: "pull"
    milestone = Enum.find(repository["milestones"], &(&1["title"] == thing["milestone"]))

    %{
      "__typename" => thing["kind"],
      "id" => thing["id"],
      "number" => thing["number"],
      "title" => thing["title"],
      "url" => "https://github.com/#{name}/#{kind}/#{thing["number"]}",
      "body" => thing["body"],
      "state" => thing["state"],
      "createdAt" => thing["created_at"],
      "updatedAt" => thing["updated_at"],
      "closedAt" => thing["closed_at"],
      "author" => thing["author"] && user(state, thing["author"]),
      "authorAssociation" => association(state, thing["author"]),
      "repository" => %{"nameWithOwner" => name, "id" => repository["id"]},
      "milestone" =>
        milestone &&
          %{
            "id" => milestone["id"],
            "title" => milestone["title"],
            "dueOn" => milestone["due_on"]
          },
      "labels" => page(for(label <- thing["labels"], do: World.label(slug, label))),
      "assignees" => page(for(login <- thing["assignees"], do: user(state, login))),
      "projectItems" => page(items(state, thing)),
      "comments" =>
        page(for(comment <- thing["comments"], do: comment_node(name, thing, comment, state)))
    }
  end

  defp issue_node(state, repository, issue) do
    state
    |> common(repository, issue)
    |> Map.merge(%{
      "issueType" => issue["type"] && %{"name" => issue["type"]},
      "stateReason" => if(issue["state"] == "CLOSED", do: "COMPLETED"),
      "closedByPullRequestsReferences" => page([])
    })
  end

  defp pull_node(state, repository, pull) do
    name = repository["name"]

    rollup =
      pull["checks"] && %{"state" => pull["checks"], "contexts" => page(checks(repository, pull))}

    state
    |> common(repository, pull)
    |> Map.merge(%{
      "state" => pull["state"],
      "isDraft" => pull["draft"],
      "headRefName" => pull["branch"],
      "baseRefName" => pull["base"],
      "headRefOid" => pull["head"],
      "isCrossRepository" => false,
      "mergedAt" => pull["merged_at"],
      "merged" => pull["state"] == "MERGED",
      "mergeCommit" => pull["merge_commit"] && %{"oid" => pull["merge_commit"]},
      "mergeable" => if(pull["conflict"], do: "CONFLICTING", else: "MERGEABLE"),
      "mergeStateStatus" => if(pull["conflict"], do: "DIRTY", else: "CLEAN"),
      "reviewDecision" => pull["review"],
      "reviews" => page([]),
      "additions" => 12,
      "deletions" => 3,
      "changedFiles" => 2,
      "closingIssuesReferences" =>
        page(
          for(
            n <- pull["closes"],
            do: %{"number" => n, "repository" => %{"nameWithOwner" => name}}
          )
        ),
      "commits" =>
        page([
          %{
            "commit" => %{
              "oid" => pull["head"],
              "committedDate" => pull["updated_at"],
              "statusCheckRollup" => rollup
            }
          }
        ])
    })
  end

  defp checks(repository, pull) do
    for run <- repository["check_runs"], run["pull"] in [nil, pull["number"]] do
      %{
        "__typename" => "CheckRun",
        "name" => run["name"],
        "status" => String.upcase(run["status"] || "completed"),
        "conclusion" => run["conclusion"] && String.upcase(run["conclusion"]),
        "detailsUrl" => "https://github.com/#{repository["name"]}/actions"
      }
    end
  end

  defp comment_node(name, thing, comment, state \\ nil) do
    kind = if thing["kind"] == "Issue", do: "issues", else: "pull"

    %{
      "id" => comment["id"],
      "body" => comment["body"],
      "url" =>
        "https://github.com/#{name}/#{kind}/#{thing["number"]}#issuecomment-#{comment["id"]}",
      "createdAt" => comment["created_at"],
      "author" =>
        if(state, do: user(state, comment["author"]), else: %{"login" => comment["author"]}),
      "authorAssociation" => if(state, do: association(state, comment["author"]), else: "OWNER")
    }
  end

  defp user(state, login) do
    kind = state["users"][login] || "User"

    %{
      "__typename" => kind,
      "id" => "U_" <> login,
      "login" => login,
      "name" => login,
      "isViewer" => login == state["viewer"],
      "url" => "https://github.com/#{String.replace(login, "[bot]", "")}"
    }
  end

  defp association(state, login) do
    trusted = for {_, list} <- state["trusted"], account <- list["accounts"] || [], do: account

    cond do
      login == state["viewer"] -> "OWNER"
      login in trusted -> "MEMBER"
      true -> "NONE"
    end
  end

  defp node(state, id, query, variables) do
    board = board(state, id)

    cond do
      board ->
        board_node(board)

      found = thing(state, id) ->
        {name, thing} = found
        repository = repository(state, name)

        if thing["kind"] == "Issue",
          do: issue_node(state, repository, thing),
          else: pull_node(state, repository, thing)

      repository = Enum.find(repositories(state), &(&1["id"] == id)) ->
        repository_node(state, repository, query, variables)

      true ->
        nil
    end
  end

  defp page(nodes),
    do: %{"nodes" => nodes, "totalCount" => length(nodes), "pageInfo" => last_page()}

  defp last_page, do: %{"hasNextPage" => false, "endCursor" => nil}

  ## The state

  def repositories(state), do: Map.values(state["github"]["repositories"])
  def repository(state, name), do: state["github"]["repositories"][String.downcase(name)]
  defp owner(repository), do: repository["name"] |> String.split("/") |> hd() |> String.downcase()
  defp board(state, id), do: Enum.find(state["github"]["boards"], &(&1["id"] == id))

  # An issue or a pull request by its id, with the name of its repository.
  defp thing(state, id) do
    Enum.find_value(repositories(state), fn repository ->
      found = Enum.find(repository["issues"] ++ repository["pulls"], &(&1["id"] == id))
      found && {repository["name"], found}
    end)
  end

  defp item(state, id) do
    Enum.find_value(repositories(state), fn repository ->
      found =
        Enum.find(
          repository["issues"] ++ repository["pulls"],
          &((&1["board"] || %{})["item"] == id)
        )

      found && {repository["name"], found}
    end)
  end

  defp change(state, name, id, change) do
    update_in(state, ["github", "repositories", String.downcase(name)], fn repository ->
      update = fn things ->
        Enum.map(things, fn thing ->
          if thing["id"] == id,
            do: thing |> change.() |> Map.put("updated_at", World.now()),
            else: thing
        end)
      end

      repository |> Map.update!("issues", update) |> Map.update!("pulls", update)
    end)
  end

  defp comment(state, name, thing, body, author \\ nil) do
    {number, state} = next(state)

    comment = %{
      "id" => "IC_#{number}",
      "author" => author || state["viewer"],
      "body" => to_string(body),
      "created_at" => World.now()
    }

    state =
      state
      |> change(name, thing["id"], &Map.update!(&1, "comments", fn all -> all ++ [comment] end))
      |> World.record("GitHub", "Comment", "#{name}##{thing["number"]}", %{
        "text" => comment["body"]
      })

    {comment, state}
  end

  defp new_issue(state, name, fields) do
    repository = repository(state, name)
    slug = World.slug(name)
    numbers = for thing <- repository["issues"] ++ repository["pulls"], do: thing["number"]
    number = Enum.max([0 | numbers]) + 1

    issue = %{
      "id" => "I_#{slug}_#{number}",
      "kind" => "Issue",
      "number" => number,
      "title" => to_string(fields["title"]),
      "body" => to_string(fields["body"] || ""),
      "author" => state["viewer"],
      "state" => "OPEN",
      "closed_at" => nil,
      "created_at" => World.now(),
      "updated_at" => World.now(),
      "labels" => names(fields["labels"]),
      "assignees" => names(fields["assignees"]),
      "milestone" => nil,
      "type" => nil,
      "scenario" => "happy",
      "board" => nil,
      "comments" => []
    }

    state =
      state
      |> update_in(["github", "repositories", String.downcase(name), "issues"], &(&1 ++ [issue]))
      |> World.record("GitHub", "New issue", "#{name}##{number}", %{"title" => issue["title"]})

    {issue, state}
  end

  defp names(list),
    do:
      for(
        item <- List.wrap(list),
        do: if(is_map(item), do: item["name"] || item["login"], else: item)
      )

  defp next(state), do: {state["next"], Map.update!(state, "next", &(&1 + 1))}

  ## Git of the pilot

  # The bare repository that is the server of this one in a pilot, or nil.
  defp remote(repository) do
    with "" <> folder <- Application.get_env(:koba, :simulator_remotes),
         path = Path.join(folder, repository["name"] <> ".git"),
         true <- File.dir?(path),
         do: path,
         else: (_ -> nil)
  end

  defp git(remote, arguments, trim? \\ true) do
    {output, status} =
      Koba.Program.cmd("git", ["--git-dir", remote | arguments],
        stderr_to_stdout: true,
        env: [{"GIT_DIR", nil}]
      )

    {if(trim?, do: String.trim(output), else: output), status}
  end

  # Only what the query asks for, because each fact starts Git.
  defp git_facts(repository, query) do
    remote = remote(repository)
    branch = repository["default_branch"]

    if remote && query =~ ~r/defaultBranchRef|refs\(|releases\(|latestRelease|pushedAt/ do
      head =
        case git(remote, ["rev-parse", "--verify", "-q", "refs/heads/#{branch}"]) do
          {oid, 0} -> oid
          _ -> nil
        end

      {date, _} = git(remote, ["log", "-1", "--format=%cI", branch])
      {count, _} = git(remote, ["rev-list", "--count", "--since=30.days", branch])

      format = "%(refname:short)%09%(objectname)%09%(*objectname)%09%(creatordate:iso8601-strict)"

      {lines, _} =
        git(remote, ["for-each-ref", "--sort=-creatordate", "--format=#{format}", "refs/tags"])

      tags =
        for line <- String.split(lines, "\n", trim: true),
            [name, oid, peeled, at] <- [String.split(line, "\t")] do
          %{name: name, oid: if(peeled == "", do: oid, else: peeled), at: at}
        end

      commits =
        case Integer.parse(count) do
          {number, _} -> number
          :error -> 0
        end

      %{
        head: head,
        pushed_at: if(date =~ ~r/\A\d{4}-/, do: utc(date)),
        commits: commits,
        tags: tags
      }
    else
      %{}
    end
  end

  defp utc(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> DateTime.to_iso8601(time)
      _ -> nil
    end
  end

  defp tags(repository, git) do
    found =
      git[:tags] ||
        for name <- repository["tags"] do
          oid = :crypto.hash(:sha, name) |> Base.encode16(case: :lower)
          %{name: name, oid: oid, at: World.ago(1)}
        end

    for tag <- found do
      commit = %{
        "__typename" => "Commit",
        "oid" => tag.oid,
        "committedDate" => utc(tag.at) || tag.at
      }

      %{"name" => tag.name, "target" => Map.put(commit, "target", commit)}
    end
  end

  defp releases(repository, git) do
    tags = Map.new(tags(repository, git), &{&1["name"], &1["target"]["oid"]})

    for release <- Enum.sort_by(repository["releases"], & &1["at"], :desc) do
      %{
        "name" => release["name"],
        "tagName" => release["tag"],
        "url" => "https://github.com/#{repository["name"]}/releases/tag/#{release["tag"]}",
        "description" => release["body"],
        "publishedAt" => release["at"],
        "createdAt" => release["at"],
        "isDraft" => release["draft"],
        "isPrerelease" => false,
        "tagCommit" => tags[release["tag"]] && %{"oid" => tags[release["tag"]]}
      }
    end
  end

  ## REST

  @doc "Answers a REST request. `path` is the list of its parts. Gives the status and the body."
  def rest(method, path, body, query \\ %{})

  def rest("GET", ["user"], _body, _query),
    do: World.get(&{200, %{"login" => &1["viewer"], "type" => "User"}})

  def rest("GET", ["rate_limit"], _body, _query),
    do: {200, %{"rate" => %{"limit" => 5000, "remaining" => 4999}}}

  def rest(method, ["repos", owner, name | rest], body, query) do
    full = "#{owner}/#{name}"

    {answer, wrote?} =
      World.get_and_update(fn state ->
        case repository(state, full) do
          nil ->
            {{{404, %{"message" => "Not Found"}}, false}, state}

          repository ->
            case repo_rest(method, rest, body || %{}, query, repository, state) do
              # A write gives the new state too.
              {{_status, _body} = answer, state} -> {{answer, true}, state}
              answer -> {{answer, false}, state}
            end
        end
      end)

    if wrote?, do: World.tell()

    if match?({501, _}, answer),
      do: World.unknown("GitHub", "#{method} /repos/#{full}/#{Enum.join(rest, "/")}")

    answer
  end

  # The search of issues: `repo:OWNER/NAME is:issue WORDS`. An issue with one of the words is found.
  def rest("GET", ["search", "issues"], _body, query) do
    text = to_string(query["q"])
    [_, full] = Regex.run(~r{repo:(\S+)}, text) || [nil, ""]

    words =
      for word <- String.split(text), not String.contains?(word, ":"), do: String.downcase(word)

    World.get(fn state ->
      repository = repository(state, full)

      items =
        for issue <- (repository && repository["issues"]) || [],
            title = String.downcase(issue["title"]),
            Enum.any?(words, &String.contains?(title, &1)),
            do: rest_issue(state, repository, issue)

      {200, %{"total_count" => length(items), "items" => items}}
    end)
  end

  def rest(method, path, _body, _query) do
    World.unknown("GitHub", "#{method} /#{Enum.join(path, "/")}")

    {501,
     %{"message" => "The simulator of GitHub does not know #{method} /#{Enum.join(path, "/")}"}}
  end

  defp repo_rest("GET", [], _body, _query, repository, _state) do
    {200,
     %{
       "full_name" => repository["name"],
       "default_branch" => repository["default_branch"],
       "private" => repository["private"],
       "archived" => repository["archived"],
       "description" => repository["description"],
       "allow_merge_commit" => true,
       "allow_squash_merge" => true
     }}
  end

  defp repo_rest("GET", ["issues"], _body, query, repository, state) do
    wanted = query["state"] || "open"

    found =
      for issue <- repository["issues"],
          wanted == "all" or String.downcase(issue["state"]) == wanted,
          do: rest_issue(state, repository, issue)

    {200, found}
  end

  defp repo_rest("POST", ["issues"], body, _query, repository, state) do
    {issue, state} = new_issue(state, repository["name"], body)
    {{201, rest_issue(state, repository, issue)}, state}
  end

  defp repo_rest(method, ["issues", number | rest], body, _query, repository, state) do
    name = repository["name"]

    case Enum.find(
           repository["issues"] ++ repository["pulls"],
           &(to_string(&1["number"]) == number)
         ) do
      nil ->
        {404, %{"message" => "Not Found"}}

      thing ->
        again = fn state -> thing(state, thing["id"]) |> elem(1) end

        case {method, rest} do
          {"GET", []} ->
            {200, rest_issue(state, repository, thing)}

          {"PATCH", []} ->
            fields = issue_fields(body)

            state =
              state
              |> change(name, thing["id"], &Map.merge(&1, fields))
              |> World.record("GitHub", action(fields), "#{name}##{number}", body)

            {{200, rest_issue(state, repository, again.(state))}, state}

          {"GET", ["comments"]} ->
            {200, for(c <- thing["comments"], do: rest_comment(state, name, thing, c))}

          {"POST", ["comments"]} ->
            {comment, state} = comment(state, name, thing, body["body"])
            {{201, rest_comment(state, name, thing, comment)}, state}

          {"POST", ["assignees"]} ->
            logins = Enum.uniq(thing["assignees"] ++ names(body["assignees"]))

            state =
              state
              |> change(name, thing["id"], &Map.put(&1, "assignees", logins))
              |> World.record("GitHub", "Assign", "#{name}##{number}", body)

            {{201, rest_issue(state, repository, again.(state))}, state}

          {"DELETE", ["assignees"]} ->
            logins = thing["assignees"] -- names(body["assignees"])

            state =
              state
              |> change(name, thing["id"], &Map.put(&1, "assignees", logins))
              |> World.record("GitHub", "Remove the assignee", "#{name}##{number}", body)

            {{200, rest_issue(state, repository, again.(state))}, state}

          {"POST", ["labels"]} ->
            labels = Enum.uniq(thing["labels"] ++ names(body["labels"]))

            state =
              state
              |> change(name, thing["id"], &Map.put(&1, "labels", labels))
              |> World.record("GitHub", "Add labels", "#{name}##{number}", body)

            {{200, for(label <- labels, do: %{"name" => label})}, state}

          _ ->
            {501, %{"message" => "The simulator of GitHub does not know this path of an issue"}}
        end
    end
  end

  defp repo_rest("GET", ["pulls"], _body, query, repository, state) do
    wanted = query["state"] || "open"

    found =
      for pull <- repository["pulls"],
          wanted == "all" or String.downcase(pull["state"]) == wanted or
            (wanted == "closed" and pull["state"] == "MERGED"),
          # `head` is OWNER:BRANCH.
          query["head"] == nil or
            pull["branch"] == query["head"] |> String.split(":") |> List.last(),
          do: rest_pull(state, repository, pull)

    {200, found}
  end

  defp repo_rest("POST", ["pulls"], body, _query, repository, state) do
    name = repository["name"]
    numbers = for thing <- repository["issues"] ++ repository["pulls"], do: thing["number"]
    number = Enum.max([0 | numbers]) + 1
    branch = body["head"] |> to_string() |> String.split(":") |> List.last()

    pull = %{
      "id" => "PR_#{World.slug(name)}_#{number}",
      "kind" => "PullRequest",
      "number" => number,
      "title" => to_string(body["title"]),
      "body" => to_string(body["body"] || ""),
      "author" => state["viewer"],
      "state" => "OPEN",
      "draft" => body["draft"] == true,
      "branch" => branch,
      "base" => body["base"] || repository["default_branch"],
      "head" => :crypto.hash(:sha, "#{name}##{number}") |> Base.encode16(case: :lower),
      "merge_commit" => nil,
      "merged_at" => nil,
      "created_at" => World.now(),
      "updated_at" => World.now(),
      "labels" => [],
      "assignees" => [],
      "milestone" => nil,
      "checks" => nil,
      "review" => nil,
      "conflict" => false,
      "closes" => [],
      "board" => nil,
      "comments" => []
    }

    state =
      state
      |> update_in(["github", "repositories", String.downcase(name), "pulls"], &(&1 ++ [pull]))
      |> World.record("GitHub", "New pull request", "#{name}##{number}", %{
        "title" => pull["title"],
        "head" => branch
      })

    {{201, rest_pull(state, repository, pull)}, state}
  end

  # A change of a pull request is the same as the one of an issue.
  defp repo_rest("PATCH", ["pulls", number], body, query, repository, state),
    do: repo_rest("PATCH", ["issues", number], body, query, repository, state)

  defp repo_rest("GET", ["pulls", number], _body, _query, repository, state) do
    case Enum.find(repository["pulls"], &(to_string(&1["number"]) == number)) do
      nil -> {404, %{"message" => "Not Found"}}
      pull -> {200, rest_pull(state, repository, pull)}
    end
  end

  defp repo_rest("GET", ["commits", sha, "check-runs"], _body, _query, repository, _state) do
    runs = check_runs(repository, sha)
    {200, %{"total_count" => length(runs), "check_runs" => runs}}
  end

  defp repo_rest("GET", ["commits", sha, "status"], _body, _query, _repository, _state),
    do: {200, %{"state" => "success", "sha" => sha, "statuses" => [], "total_count" => 0}}

  defp repo_rest("GET", ["commits"], _body, _query, repository, _state) do
    commits =
      with "" <> remote <- remote(repository),
           {text, 0} <-
             git(remote, ["log", "-20", "--format=%H\t%s", repository["default_branch"]]) do
        for line <- String.split(text, "\n", trim: true),
            [sha, title] = String.split(line, "\t", parts: 2),
            do: %{"sha" => sha, "commit" => %{"message" => title}}
      else
        _ -> []
      end

    {200, commits}
  end

  defp repo_rest("GET", ["actions", "runs", id, "jobs"], _body, _query, repository, _state) do
    case Enum.find(repository["workflow_runs"], &(to_string(&1["id"]) == id)) do
      nil ->
        {404, %{"message" => "Not Found"}}

      run ->
        job = %{
          "id" => run["id"],
          "name" => run["name"],
          "status" => run["status"],
          "conclusion" => run["conclusion"],
          "html_url" => "https://github.com/#{repository["name"]}/actions/runs/#{run["id"]}",
          "steps" => [
            %{"name" => "Run the checks", "number" => 1, "conclusion" => run["conclusion"]}
          ]
        }

        {200, %{"total_count" => 1, "jobs" => [job]}}
    end
  end

  defp repo_rest("GET", ["actions", "jobs", id, "logs"], _body, _query, _repository, _state),
    do: {200, "The simulated log of job #{id}.\nError: the check failed in the pilot.\n"}

  defp repo_rest("GET", ["actions", "runs"], _body, query, repository, _state) do
    runs =
      for run <- repository["workflow_runs"],
          query["branch"] in [nil, run["branch"]],
          query["status"] in [nil, run["status"], run["conclusion"]] do
        %{
          "id" => run["id"],
          "name" => run["name"],
          "display_title" => run["title"] || run["name"],
          "run_number" => run["id"],
          "event" => "push",
          "head_branch" => run["branch"],
          "head_sha" => :crypto.hash(:sha, "run#{run["id"]}") |> Base.encode16(case: :lower),
          "status" => run["status"],
          "conclusion" => run["conclusion"],
          "html_url" => "https://github.com/#{repository["name"]}/actions/runs/#{run["id"]}",
          "created_at" => run["at"],
          "updated_at" => run["at"],
          "run_started_at" => run["at"]
        }
      end

    {200, %{"total_count" => length(runs), "workflow_runs" => runs}}
  end

  defp repo_rest("GET", ["releases"], _body, _query, repository, _state),
    do:
      {200,
       Enum.map(
         Enum.sort_by(repository["releases"], & &1["at"], :desc),
         &rest_release(repository, &1)
       )}

  defp repo_rest("GET", ["releases", "latest"], _body, _query, repository, _state) do
    case Enum.sort_by(repository["releases"], & &1["at"], :desc) do
      [release | _] -> {200, rest_release(repository, release)}
      [] -> {404, %{"message" => "Not Found"}}
    end
  end

  defp repo_rest("GET", ["releases", "tags", tag], _body, _query, repository, _state) do
    case Enum.find(repository["releases"], &(&1["tag"] == tag)) do
      nil -> {404, %{"message" => "Not Found"}}
      release -> {200, rest_release(repository, release)}
    end
  end

  defp repo_rest("POST", ["releases"], body, _query, repository, state) do
    name = repository["name"]
    tag = to_string(body["tag_name"])

    if Enum.any?(repository["releases"], &(&1["tag"] == tag)) do
      {422, %{"message" => "Validation Failed", "errors" => [%{"code" => "already_exists"}]}}
    else
      release = %{
        "tag" => tag,
        "name" => body["name"] || tag,
        "body" => body["body"] || "",
        "draft" => body["draft"] == true,
        "at" => World.now()
      }

      state =
        state
        |> update_in(
          ["github", "repositories", String.downcase(name), "releases"],
          &[release | &1]
        )
        |> World.record("GitHub", "New release", "#{name} #{tag}", %{"notes" => release["body"]})

      {{201, rest_release(repository, release)}, state}
    end
  end

  defp repo_rest("GET", ["dependabot", "alerts"], _body, _query, _repository, _state),
    do: {200, []}

  defp repo_rest("GET", ["milestones"], _body, _query, repository, _state),
    do:
      {200,
       for(
         m <- repository["milestones"],
         do: %{
           "title" => m["title"],
           "due_on" => m["due_on"],
           "state" => String.downcase(m["state"])
         }
       )}

  defp repo_rest("GET", ["labels"], _body, _query, repository, _state),
    do: {200, for(l <- repository["labels"], do: %{"name" => l["name"]})}

  defp repo_rest(_method, _path, _body, _query, _repository, _state),
    do: {501, %{"message" => "The simulator of GitHub does not know this path"}}

  defp check_runs(repository, sha) do
    pull = Enum.find(repository["pulls"], &(&1["head"] == sha))

    for run <- repository["check_runs"],
        run["pull"] == (pull && pull["number"]) or run["pull"] == nil do
      status = run["status"] || "completed"

      %{
        "name" => run["name"],
        "status" => status,
        "conclusion" => if(status in @open, do: nil, else: run["conclusion"] || "success"),
        "head_sha" => sha,
        "html_url" => "https://github.com/#{repository["name"]}/actions"
      }
    end
  end

  defp issue_fields(body) do
    state =
      case body["state"] do
        "closed" -> %{"state" => "CLOSED", "closed_at" => World.now()}
        "open" -> %{"state" => "OPEN", "closed_at" => nil}
        _ -> %{}
      end

    text = Map.take(body, ~w(title body))

    lists =
      for field <- ~w(assignees labels),
          is_map_key(body, field),
          into: %{},
          do: {field, names(body[field])}

    state |> Map.merge(text) |> Map.merge(lists)
  end

  defp action(%{"state" => "CLOSED"}), do: "Close"
  defp action(%{"state" => "OPEN"}), do: "Open again"
  defp action(%{"assignees" => _}), do: "Assign"
  defp action(_fields), do: "Change"

  defp rest_issue(state, repository, issue) do
    name = repository["name"]
    kind = if issue["kind"] == "Issue", do: "issues", else: "pull"

    %{
      "id" => issue["number"],
      "node_id" => issue["id"],
      "number" => issue["number"],
      "title" => issue["title"],
      "body" => issue["body"],
      "state" =>
        String.downcase(if(issue["state"] == "MERGED", do: "CLOSED", else: issue["state"])),
      "state_reason" => if(issue["state"] == "CLOSED", do: "completed"),
      "html_url" => "https://github.com/#{name}/#{kind}/#{issue["number"]}",
      "url" => "#{Koba.Outside.base()}/github/repos/#{name}/issues/#{issue["number"]}",
      "user" => rest_user(state, issue["author"]),
      "author_association" => association(state, issue["author"]),
      "labels" => for(label <- issue["labels"], do: %{"name" => label}),
      "assignees" => for(login <- issue["assignees"], do: rest_user(state, login)),
      "milestone" => issue["milestone"] && %{"title" => issue["milestone"]},
      "comments" => length(issue["comments"]),
      "created_at" => issue["created_at"],
      "updated_at" => issue["updated_at"],
      "closed_at" => issue["closed_at"]
    }
  end

  defp rest_pull(state, repository, pull) do
    state
    |> rest_issue(repository, pull)
    |> Map.merge(%{
      "draft" => pull["draft"],
      "merged" => pull["state"] == "MERGED",
      "merged_at" => pull["merged_at"],
      "head" => %{"ref" => pull["branch"], "sha" => pull["head"]},
      "base" => %{"ref" => pull["base"]},
      "mergeable" => not pull["conflict"]
    })
  end

  defp rest_comment(state, name, thing, comment) do
    %{
      "id" => comment["id"],
      "body" => comment["body"],
      "html_url" => comment_node(name, thing, comment)["url"],
      "user" => rest_user(state, comment["author"]),
      "author_association" => association(state, comment["author"]),
      "created_at" => comment["created_at"],
      "updated_at" => comment["created_at"]
    }
  end

  defp rest_user(_state, nil), do: nil

  defp rest_user(state, login),
    do: %{"login" => login, "type" => state["users"][login] || "User"}

  defp rest_release(repository, release) do
    %{
      "tag_name" => release["tag"],
      "name" => release["name"],
      "body" => release["body"],
      "draft" => release["draft"],
      "prerelease" => false,
      "html_url" => "https://github.com/#{repository["name"]}/releases/tag/#{release["tag"]}",
      "created_at" => release["at"],
      "published_at" => release["at"]
    }
  end

  @doc "The check runs of a commit as lines for the script `gh`: status, conclusion, name."
  def check_lines(name, sha) do
    World.get(fn state ->
      case repository(state, name) do
        nil ->
          ""

        repository ->
          Enum.map_join(check_runs(repository, sha), fn run ->
            "#{run["status"]}\t#{run["conclusion"] || ""}\t#{run["name"]}\n"
          end)
      end
    end)
  end
end
