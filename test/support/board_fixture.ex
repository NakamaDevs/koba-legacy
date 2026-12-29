defmodule Koba.BoardFixture do
  @moduledoc """
  A false GitHub in the memory of one test, for `docs/specs/k44-keep-the-board-current.md`. It has items, pages
  of two, and a board. It writes down each request, and it does the changes. All names are invented.
  """
  import ExUnit.Callbacks

  alias Koba.Workspace

  @statuses ["Todo", "In Progress", "Stale", "Blocked", "Done"]

  @rules %{
    "schema_version" => 1,
    "board" => 5,
    "text_from" => ["example-owner"],
    "milestones" => [
      %{"name" => "Server v1", "labels" => ["component:server"], "about" => "The server"},
      %{"name" => "Tooling", "labels" => ["component:tooling"], "about" => "Build and tests"}
    ]
  }

  def rules(changes \\ %{}), do: Map.merge(@rules, changes)

  @doc "Starts GitHub with these items, and a `koba.json` with the task for `example/repo`."
  def github!(items, options \\ []) do
    state = %{
      items: Map.new(items, &{&1.id, &1}),
      milestones: ["Server v1", "Tooling"],
      labels: ["component:server", "component:tooling", "bug"],
      statuses: Enum.map(@statuses, &{"s-#{&1}", &1}),
      files: %{".koba/board.json" => Jason.encode!(options[:rules] || rules())},
      requests: [],
      # Gets the operation, the variables, and the number of the change. It can give an answer or :lost.
      break: fn _operation, _variables, _change -> nil end,
      changes: 0
    }

    pid = start_supervised!({Agent, fn -> Map.merge(state, Map.new(options[:github] || [])) end})
    Application.put_env(:koba, :tracker_options, plug: &answer(pid, &1), retry: false)
    token = System.get_env("GITHUB_TOKEN")
    System.put_env("GITHUB_TOKEN", "synthetic")

    on_exit(fn ->
      Application.delete_env(:koba, :tracker_options)
      if token, do: System.put_env("GITHUB_TOKEN", token), else: System.delete_env("GITHUB_TOKEN")
    end)

    config!(options[:board] || %{}, options[:entry] || %{})
    pid
  end

  def config!(board, entry \\ %{}) do
    file = Path.join(System.tmp_dir!(), "koba-board-#{System.unique_integer([:positive])}.json")
    entry = Map.merge(%{"repository" => "example/repo", "board" => board}, entry)
    File.write!(file, Jason.encode!(%{"schema_version" => 1, "repositories" => [entry]}))
    :ok = Workspace.read_config(file)
    File.rm!(file)
  end

  @doc "An open issue of the owner on the board, in Todo. `changes` replaces fields."
  def issue(number, changes \\ []) do
    Map.merge(
      %{
        id: "I#{number}",
        kind: "Issue",
        number: number,
        title: "Item #{number}",
        body: "Text of #{number}",
        author: "example-owner",
        state: "OPEN",
        created_at: "2026-12-01T10:00:00Z",
        milestone: nil,
        labels: [],
        assignees: [],
        on_board: true,
        status: "Todo",
        status_at: "2026-12-01T10:00:00Z",
        commented_at: nil,
        committed_at: "2026-12-01T10:00:00Z",
        branch: "topic-#{number}",
        closes: []
      },
      Map.new(changes)
    )
  end

  def pull(number, changes \\ []),
    do: Map.merge(issue(number, id: "P#{number}", kind: "PullRequest"), Map.new(changes))

  def item(github, id), do: Agent.get(github, & &1.items[id])

  @doc "A person changes an item."
  def person(github, id, changes),
    do:
      Agent.update(
        github,
        &update_in(&1.items[id], fn item -> Map.merge(item, Map.new(changes)) end)
      )

  def set(github, changes), do: Agent.update(github, &Map.merge(&1, Map.new(changes)))

  @doc "All requests as `{operation, variables}`, the oldest first. A change has the name of its field in GraphQL."
  def requests(github), do: Agent.get(github, &Enum.reverse(&1.requests))

  def changes(github),
    do: for({"mutation " <> name, variables} <- requests(github), do: {name, variables})

  def forget(github), do: Agent.update(github, &%{&1 | requests: []})

  ## The work of the task

  @doc "Starts the server of the tasks, without its clock."
  def server!, do: start_supervised!({Koba.Tasks.Supervisor, tick?: false})

  @doc "Makes a preview as the button does, and waits for it."
  def preview! do
    {:ok, _} = Koba.Tasks.start(Koba.Upkeep.task("example/repo"))
    settle!()
  end

  @doc "Waits until no job works on the board, and gives the newest preview."
  def settle! do
    Koba.Tasks.subscribe()
    wait(System.monotonic_time(:millisecond) + 20_000)
    Phoenix.PubSub.unsubscribe(Koba.PubSub, "tasks")
    Koba.Upkeep.current("example/repo")
  end

  defp wait(limit) do
    if Koba.Upkeep.busy?("example/repo") do
      left = limit - System.monotonic_time(:millisecond)
      if left <= 0, do: raise("The job for the board does not end")

      receive do
        {:task_changed, _} -> :ok
      after
        min(left, 200) -> :ok
      end

      wait(limit)
    end
  end

  @doc "Accepts all rows, or the rows of these items, with their proposed values. Then it waits for the run."
  def accept!(preview, ids \\ nil) do
    values =
      for row <- preview.rows,
          ids == nil or row.item["id"] in ids,
          into: %{},
          do: {row.id, Koba.Upkeep.value_text(row.after)}

    :ok = Koba.Upkeep.accept(preview.id, values, "this computer")
    settle!()
  end

  @doc "The row of a field of an item."
  def row_of(preview, id, key),
    do: Enum.find(preview.rows, &(&1.item["id"] == id and &1.key == key))

  ## The answers

  defp answer(pid, conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    %{"query" => query, "variables" => variables} = Jason.decode!(body)
    operation = operation(query)

    result =
      Agent.get_and_update(pid, fn state ->
        change? = String.starts_with?(operation, "mutation ")
        state = %{state | requests: [{operation, variables} | state.requests]}
        state = if change?, do: %{state | changes: state.changes + 1}, else: state

        case state.break.(operation, variables, state.changes) || nil do
          nil -> do_it(operation, variables, query, state)
          # GitHub does the change, and its answer does not arrive.
          :lost -> {:lost, elem(do_it(operation, variables, query, state), 1)}
          other -> {other, state}
        end
      end)

    case result do
      :lost ->
        Req.Test.transport_error(conn, :timeout)

      :down ->
        Req.Test.transport_error(conn, :econnrefused)

      {:http, status} ->
        conn |> Plug.Conn.put_status(status) |> Req.Test.json(%{message: "No"})

      {:error, type, message} ->
        Req.Test.json(conn, %{data: nil, errors: [%{type: type, message: message}]})

      data ->
        Req.Test.json(conn, %{data: data})
    end
  end

  defp operation("mutation" <> _ = query) do
    [_, name] = Regex.run(~r/\{ (\w+)\(input/, query)
    "mutation " <> name
  end

  defp operation(query), do: ~r/\Aquery (\w+)/ |> Regex.run(query) |> List.last()

  defp do_it("BoardFiles", _variables, query, state) do
    found =
      for [_, key, path] <- Regex.scan(~r/(f\d+): object\(expression: "HEAD:([^"]+)"/, query),
          into: %{},
          do: {key, state.files[path] && %{text: state.files[path], isTruncated: false}}

    {%{repository: found}, state}
  end

  defp do_it("BoardFolders", _variables, query, state) do
    found =
      for [_, key, folder] <- Regex.scan(~r/(t\d+): object\(expression: "HEAD:([^"]*)"/, query),
          into: %{} do
        folder = if folder == "", do: ".", else: folder

        names =
          for {path, _} <- state.files, Path.dirname(path) == folder, do: Path.basename(path)

        {key, %{entries: for(name <- names, do: %{name: name, type: "blob"})}}
      end

    {%{repository: found}, state}
  end

  defp do_it("BoardList", _variables, _query, state),
    do: {%{repository: %{projectsV2: %{nodes: [%{number: 5, closed: false}]}}}, state}

  defp do_it("BoardProject", _variables, _query, state) do
    options = for {id, name} <- state.statuses, do: %{id: id, name: name}
    board = %{id: "B", title: "Example", closed: false, field: %{id: "F", options: options}}
    {%{repositoryOwner: %{projectV2: board}}, state}
  end

  defp do_it("BoardMilestones", variables, _query, state),
    do:
      {page(
         "milestones",
         for(name <- state.milestones, do: %{id: "m-#{name}", title: name}),
         variables
       ), state}

  defp do_it("BoardLabels", variables, _query, state),
    do:
      {page("labels", for(name <- state.labels, do: %{id: "l-#{name}", name: name}), variables),
       state}

  defp do_it("BoardIssues", variables, _query, state),
    do: {page("issues", open(state, "Issue"), variables), state}

  defp do_it("BoardPulls", variables, _query, state),
    do: {page("pullRequests", open(state, "PullRequest"), variables), state}

  defp do_it("BoardItem", %{"id" => id}, _query, state),
    do: {%{node: state.items[id] && shape(state.items[id])}, state}

  defp do_it("mutation " <> name, variables, _query, state) do
    id = variables["id"] || String.replace_prefix(variables["item"], "on-", "")
    values = variables["values"]

    state =
      update_in(state.items[id], fn item ->
        case name do
          update when update in ["updateIssue", "updatePullRequest"] ->
            true = update == "update" <> item.kind

            %{
              item
              | milestone:
                  variables["value"] && String.replace_prefix(variables["value"], "m-", "")
            }

          "addLabelsToLabelable" ->
            %{
              item
              | labels: item.labels ++ Enum.map(values, &String.replace_prefix(&1, "l-", ""))
            }

          "removeLabelsFromLabelable" ->
            %{
              item
              | labels: item.labels -- Enum.map(values, &String.replace_prefix(&1, "l-", ""))
            }

          "addAssigneesToAssignable" ->
            %{
              item
              | assignees:
                  item.assignees ++ Enum.map(values, &String.replace_prefix(&1, "u-", ""))
            }

          "removeAssigneesFromAssignable" ->
            %{
              item
              | assignees:
                  item.assignees -- Enum.map(values, &String.replace_prefix(&1, "u-", ""))
            }

          "updateProjectV2ItemFieldValue" ->
            {_, status} = List.keyfind(state.statuses, variables["value"], 0)
            %{item | status: status}

          "clearProjectV2ItemFieldValue" ->
            %{item | status: nil}
        end
      end)

    {%{name => %{clientMutationId: nil}}, state}
  end

  defp open(state, kind) do
    for item <- Enum.sort_by(Map.values(state.items), & &1.number),
        item.kind == kind and item.state == "OPEN",
        do: shape(item)
  end

  # Two on each page, so each test with three items has more than one page.
  defp page(field, nodes, variables) do
    first = String.to_integer(variables["after"] || "0")
    more? = length(nodes) > first + 2
    info = %{hasNextPage: more?, endCursor: to_string(first + 2)}
    %{repository: %{field => %{pageInfo: info, nodes: Enum.slice(nodes, first, 2)}}}
  end

  @doc "An item as GitHub gives it."
  def shape(item) do
    status = item.status && %{name: item.status, updatedAt: item.status_at}
    entry = %{id: "on-" <> item.id, project: %{id: "B"}, fieldValueByName: status}
    comment = item.commented_at && %{createdAt: item.commented_at}
    path = if item.kind == "Issue", do: "issues", else: "pull"

    %{
      __typename: item.kind,
      id: item.id,
      number: item.number,
      title: item.title,
      url: "https://github.com/example/repo/#{path}/#{item.number}",
      body: item.body,
      state: item.state,
      createdAt: item.created_at,
      author: item.author && %{login: item.author},
      milestone: item.milestone && %{title: item.milestone},
      labels: %{nodes: for(name <- item.labels, do: %{name: name})},
      assignees: %{nodes: for(name <- item.assignees, do: %{id: "u-#{name}", login: name})},
      comments: %{nodes: List.wrap(comment)},
      projectItems: %{nodes: if(item.on_board, do: [entry], else: [])}
    }
    |> Map.merge(
      if item.kind == "PullRequest",
        do: %{
          headRefName: item.branch,
          commits: %{nodes: [%{commit: %{committedDate: item.committed_at}}]},
          reviews: %{nodes: []},
          closingIssuesReferences: %{
            nodes:
              for(
                n <- item.closes,
                do: %{number: n, repository: %{nameWithOwner: "example/repo"}}
              )
          }
        },
        else: %{}
    )
  end
end
