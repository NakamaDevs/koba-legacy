defmodule Koba.Simulator.Linear do
  @moduledoc """
  The simulated Linear: one workspace with teams, projects and issues from `Koba.Simulator.World`. As for
  GitHub, an answer has all that the simulator knows about a thing.
  """

  alias Koba.Simulator.{Graphql, World}

  @closed ~w(completed canceled duplicate)

  @doc "Answers one GraphQL request. Gives the status and the body."
  def graphql(%{"query" => query} = body) when is_binary(query) do
    variables = body["variables"] || %{}
    fields = Graphql.fields(query, variables)

    {data, errors} =
      World.get_and_update(fn state ->
        {data, errors, state} =
          Enum.reduce(fields, {%{}, [], state}, fn field, {data, errors, state} ->
            # The fields of an input object and the ones in the text of the query are one map.
            input = if is_map(field.arguments["input"]), do: field.arguments["input"], else: %{}
            field = %{field | arguments: Map.merge(field.arguments, input)}

            case resolve(field, query, variables, state) do
              {:ok, value, state} -> {Map.put(data, field.key, value), errors, state}
              {:error, message, state} -> {data, errors ++ [message], state}
            end
          end)

        {{data, errors}, state}
      end)

    if Enum.any?(errors, &(&1 =~ "The simulator")) or fields == [],
      do: World.unknown("Linear", query)

    if Graphql.mutation?(query), do: World.tell()

    cond do
      fields == [] -> {200, %{"errors" => [%{"message" => gap("an operation without a field")}]}}
      errors == [] -> {200, %{"data" => data}}
      true -> {200, %{"errors" => Enum.map(errors, &%{"message" => &1})}}
    end
  end

  def graphql(_body), do: {400, %{"errors" => [%{"message" => "The body has no query"}]}}

  defp gap(what), do: "The simulator of Linear does not know #{what}"

  defp resolve(%{name: "viewer"}, _query, _variables, state),
    do: {:ok, person(state, state["viewer"]), state}

  defp resolve(%{name: "organization"}, _query, _variables, state) do
    linear = state["linear"]

    {:ok, %{"id" => "org-pilot", "urlKey" => linear["workspace"], "name" => linear["workspace"]},
     state}
  end

  defp resolve(%{name: "teams"}, _query, _variables, state),
    do: {:ok, page(Enum.map(state["linear"]["teams"], &team/1)), state}

  defp resolve(%{name: "users"}, _query, _variables, state),
    do: {:ok, page(for({login, "User"} <- state["users"], do: person(state, login))), state}

  defp resolve(%{name: "projects"}, _query, _variables, state),
    do: {:ok, page(Enum.map(state["linear"]["projects"], &project(state, &1))), state}

  defp resolve(%{name: "project", arguments: %{"id" => id}}, _query, _variables, state) do
    case Enum.find(state["linear"]["projects"], &(&1["id"] == id)) do
      nil -> {:error, "Entity not found: Project", state}
      project -> {:ok, project(state, project), state}
    end
  end

  defp resolve(%{name: "issue", arguments: %{"id" => id}}, _query, _variables, state) do
    case find(state, id) do
      nil -> {:error, "Entity not found: Issue - Could not find referenced Issue.", state}
      issue -> {:ok, issue(state, issue), state}
    end
  end

  defp resolve(%{name: "issues", arguments: arguments}, _query, variables, state) do
    # One query has its filter in its text, with the variables `team` and `numbers`.
    filter =
      cond do
        is_map(arguments["filter"]) ->
          arguments["filter"]

        is_map_key(variables, "numbers") ->
          %{
            "team" => %{"key" => %{"eq" => variables["team"]}},
            "number" => %{"in" => variables["numbers"]}
          }

        true ->
          %{}
      end

    found = for i <- state["linear"]["issues"], fits?(state, i, filter), do: issue(state, i)
    {:ok, page(found), state}
  end

  defp resolve(%{name: "workflowStates"}, _query, _variables, state),
    do: {:ok, page(Enum.flat_map(state["linear"]["teams"], & &1["states"])), state}

  defp resolve(%{name: "issueCreate", arguments: arguments}, _query, _variables, state) do
    teams = state["linear"]["teams"]

    case Enum.find(teams, &(&1["id"] == arguments["teamId"])) do
      nil ->
        {:error, "Entity not found: Team", state}

      team ->
        numbers = for i <- state["linear"]["issues"], i["team"] == team["key"], do: i["number"]
        number = Enum.max([0 | numbers]) + 1
        states = team["states"]

        issue = %{
          "id" => "issue-#{String.downcase(team["key"])}-#{number}",
          "identifier" => "#{team["key"]}-#{number}",
          "number" => number,
          "team" => team["key"],
          "project" => arguments["projectId"],
          "title" => to_string(arguments["title"]),
          "body" => to_string(arguments["description"] || ""),
          "state" => arguments["stateId"] || hd(states)["id"],
          "priority" => arguments["priority"] || 0,
          "assignee" => login(arguments["assigneeId"]),
          "creator" => state["viewer"],
          "scenario" => "happy",
          "created_at" => World.now(),
          "updated_at" => World.now(),
          "started_at" => nil,
          "closed_at" => nil,
          "labels" => [],
          "attachments" => [],
          "comments" => []
        }

        state =
          state
          |> update_in(["linear", "issues"], &(&1 ++ [issue]))
          |> World.record("Linear", "New issue", issue["identifier"], %{"title" => issue["title"]})

        {:ok, %{"success" => true, "issue" => issue(state, issue)}, state}
    end
  end

  defp resolve(%{name: "issueUpdate", arguments: arguments}, _query, _variables, state) do
    case find(state, arguments["id"]) do
      nil ->
        {:error, "Entity not found: Issue", state}

      issue ->
        new = state_of(state, arguments["stateId"] || arguments["state"])

        fields =
          for {given, kept} <- [
                {"title", "title"},
                {"description", "body"},
                {"projectId", "project"}
              ],
              is_map_key(arguments, given),
              into: %{},
              do: {kept, arguments[given]}

        fields =
          if new do
            Map.merge(fields, %{
              "state" => new["id"],
              "started_at" =>
                issue["started_at"] || if(new["type"] == "started", do: World.now()),
              "closed_at" => if(new["type"] in @closed, do: World.now())
            })
          else
            fields
          end

        fields =
          if is_map_key(arguments, "assigneeId"),
            do: Map.put(fields, "assignee", login(arguments["assigneeId"])),
            else: fields

        shown = if new, do: Map.put(fields, "state", new["name"]), else: fields

        state =
          state
          |> change(issue["id"], &Map.merge(&1, fields))
          |> World.record(
            "Linear",
            "Change",
            issue["identifier"],
            Map.drop(shown, ~w(started_at closed_at))
          )

        {:ok, %{"success" => true, "issue" => issue(state, find(state, issue["id"]))}, state}
    end
  end

  defp resolve(%{name: "commentCreate", arguments: arguments}, _query, _variables, state) do
    case find(state, arguments["issueId"]) do
      nil ->
        {:error, "Entity not found: Issue", state}

      issue ->
        comment = %{
          "author" => state["viewer"],
          "body" => to_string(arguments["body"]),
          "created_at" => World.now()
        }

        state =
          state
          |> change(issue["id"], &Map.update!(&1, "comments", fn all -> all ++ [comment] end))
          |> World.record("Linear", "Comment", issue["identifier"], %{"text" => comment["body"]})

        {:ok, %{"success" => true, "comment" => comment(state, issue, comment)}, state}
    end
  end

  defp resolve(%{name: "projectCreate", arguments: arguments}, _query, _variables, state) do
    {number, state} = {state["next"], Map.update!(state, "next", &(&1 + 1))}
    teams = state["linear"]["teams"]
    ids = List.wrap(arguments["teamIds"])
    team = Enum.find(teams, hd(teams), &(&1["id"] in ids))
    hex = number |> Integer.to_string() |> String.pad_leading(12, "0")

    project = %{
      "id" => "33333333-3333-4333-8333-#{hex}",
      "name" => to_string(arguments["name"]),
      "description" => to_string(arguments["description"] || ""),
      "status" => "backlog",
      "team" => team["key"]
    }

    state =
      state
      |> update_in(["linear", "projects"], &(&1 ++ [project]))
      |> World.record("Linear", "New project", project["name"], %{"team" => team["key"]})

    {:ok, %{"success" => true, "project" => project(state, project)}, state}
  end

  defp resolve(%{name: name}, _query, _variables, state),
    do: {:error, gap("the field #{name}"), state}

  ## The nodes

  defp page(nodes),
    do: %{"nodes" => nodes, "pageInfo" => %{"hasNextPage" => false, "endCursor" => nil}}

  defp team(team) do
    %{
      "id" => team["id"],
      "key" => team["key"],
      "name" => team["name"],
      "cyclesEnabled" => false,
      "activeCycle" => nil,
      "states" => page(team["states"])
    }
  end

  defp project(state, project) do
    linear = state["linear"]
    team = Enum.find(linear["teams"], &(&1["key"] == project["team"]))

    open =
      for i <- linear["issues"],
          i["project"] == project["id"],
          state_of(state, i["state"])["type"] not in @closed,
          do: %{"id" => i["id"]}

    %{
      "id" => project["id"],
      "name" => project["name"],
      "description" => project["description"],
      "url" => "https://linear.app/#{linear["workspace"]}/project/#{World.slug(project["name"])}",
      "state" => project["status"],
      "status" => %{"name" => String.capitalize(project["status"]), "type" => project["status"]},
      "teams" => page(if(team, do: [team(team)], else: [])),
      "issues" => page(Enum.take(open, 1))
    }
  end

  defp issue(state, issue) do
    linear = state["linear"]
    team = Enum.find(linear["teams"], &(&1["key"] == issue["team"]))
    now = state_of(state, issue["state"])
    project = Enum.find(linear["projects"], &(&1["id"] == issue["project"]))
    small = String.downcase(issue["identifier"])

    %{
      "id" => issue["id"],
      "identifier" => issue["identifier"],
      "previousIdentifiers" => [],
      "number" => issue["number"],
      "title" => issue["title"],
      "url" => "https://linear.app/#{linear["workspace"]}/issue/#{small}",
      "description" => issue["body"],
      "createdAt" => issue["created_at"],
      "updatedAt" => issue["updated_at"],
      "startedAt" => issue["started_at"],
      "completedAt" => if(now["type"] == "completed", do: issue["closed_at"]),
      "canceledAt" => if(now["type"] == "canceled", do: issue["closed_at"]),
      "dueDate" => nil,
      "cycle" => nil,
      "team" => team(team),
      "state" => now,
      "project" => project && %{"id" => project["id"], "name" => project["name"]},
      "assignee" => issue["assignee"] && person(state, issue["assignee"]),
      "creator" => issue["creator"] && person(state, issue["creator"]),
      "botActor" => nil,
      "priority" => issue["priority"],
      "labels" => page(for(label <- issue["labels"], do: %{"name" => label})),
      "attachments" => page(for(url <- issue["attachments"], do: %{"url" => url})),
      "comments" => page(for(c <- issue["comments"], do: comment(state, issue, c)))
    }
  end

  defp comment(state, issue, comment) do
    small = String.downcase(issue["identifier"])
    member? = state["users"][comment["author"]] == "User"

    %{
      "body" => comment["body"],
      "url" => "https://linear.app/#{state["linear"]["workspace"]}/issue/#{small}#comment",
      "createdAt" => comment["created_at"],
      "user" => if(member?, do: person(state, comment["author"])),
      "botActor" => if(member?, do: nil, else: %{"name" => comment["author"]})
    }
  end

  defp person(state, login) do
    %{
      "id" => "user-" <> login,
      "name" => login,
      "displayName" => login,
      "isMe" => login == state["viewer"]
    }
  end

  defp login("user-" <> login), do: login
  defp login(_), do: nil

  ## The state

  defp find(state, id) do
    Enum.find(state["linear"]["issues"], fn issue ->
      issue["id"] == id or String.downcase(issue["identifier"]) == String.downcase(to_string(id))
    end)
  end

  defp state_of(state, id) do
    state["linear"]["teams"] |> Enum.flat_map(& &1["states"]) |> Enum.find(&(&1["id"] == id))
  end

  defp change(state, id, change) do
    update_in(state, ["linear", "issues"], fn issues ->
      Enum.map(issues, fn issue ->
        if issue["id"] == id,
          do: issue |> change.() |> Map.put("updated_at", World.now()),
          else: issue
      end)
    end)
  end

  ## The filter of issues

  defp fits?(state, issue, filter) when is_map(filter) do
    Enum.all?(filter, fn
      {"and", parts} ->
        Enum.all?(parts, &fits?(state, issue, &1))

      {"or", parts} ->
        Enum.any?(parts, &fits?(state, issue, &1))

      {"state", rule} ->
        compare(state_of(state, issue["state"]), rule)

      {"project", rule} ->
        compare(issue["project"] && %{"id" => issue["project"]}, rule)

      {"team", rule} ->
        compare(%{"key" => issue["team"]}, rule)

      {"number", rule} ->
        compare(issue["number"], rule)

      {"cycle", rule} ->
        compare(nil, rule)

      {"updatedAt", rule} ->
        compare(issue["updated_at"], rule)

      {"createdAt", rule} ->
        compare(issue["created_at"], rule)

      {"assignee", rule} ->
        compare(issue["assignee"] && %{"id" => "user-" <> issue["assignee"]}, rule)

      {_other, _rule} ->
        true
    end)
  end

  defp fits?(_state, _issue, _filter), do: true

  # A rule for a value, or for the fields of an object.
  defp compare(value, %{} = rule) do
    Enum.all?(rule, fn
      {"null", wanted} -> is_nil(value) == wanted
      {"eq", wanted} -> same?(value, wanted)
      {"neq", wanted} -> not same?(value, wanted)
      {"in", list} -> Enum.any?(list, &same?(value, &1))
      {"nin", list} -> not Enum.any?(list, &same?(value, &1))
      {"gt", wanted} -> is_binary(value) and value > wanted
      {"gte", wanted} -> is_binary(value) and value >= wanted
      {"lt", wanted} -> is_binary(value) and value < wanted
      {field, inner} when is_map(inner) -> is_map(value) and compare(value[field], inner)
      _ -> true
    end)
  end

  defp compare(_value, _rule), do: true

  # The numbers of Linear are floats.
  defp same?(one, other) when is_number(one) and is_number(other), do: one == other
  defp same?(one, other), do: one === other
end
