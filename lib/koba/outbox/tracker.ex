defmodule Koba.Outbox.Tracker do
  @moduledoc """
  Sends a write of `Koba.Outbox.Queue` to GitHub or Linear: the assignee, the status, the end of an issue,
  and the release on the board. `Koba.TrackerWrites` makes the entries.

  `lookup/1` reads the tracker, and `deliver/1` reads it again before it writes. So a second send changes
  nothing, and Koba never removes what a person gave. A lookup that finds no write also gives the state of
  the tracker, and the queue keeps it as the expected state of the entry. A later send goes out only while
  the tracker still has this state. If not, the entry is a conflict. The sign-in is the one that Koba already has for the
  tracker. It is never in an entry.
  """

  alias Koba.{Linear, Workspace}
  alias Koba.Outbox.Write
  alias Koba.Planner
  alias Koba.Upkeep.Http

  @issue """
  query($owner: String!, $name: String!, $number: Int!) {
    viewer { id login }
    repository(owner: $owner, name: $name) {
      issue(number: $number) { id state assignees(first: 20) { nodes { id login } } }
    }
  }
  """

  @board """
  query($owner: String!, $name: String!, $number: Int!) {
    viewer { id login }
    repository(owner: $owner, name: $name) {
      projectsV2(first: 10, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes {
        id closed
        status: field(name: "Status") { ... on ProjectV2SingleSelectField { id options { id name } } }
        release: field(name: "Release") { ... on ProjectV2Field { id dataType } }
      } }
      issue(number: $number) {
        id state
        assignees(first: 20) { nodes { id login } }
        projectItems(first: 10) { nodes {
          id project { id }
          status: fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } }
          release: fieldValueByName(name: "Release") { ... on ProjectV2ItemFieldTextValue { text } }
        } }
      }
    }
  }
  """

  @linear """
  query($id: String!) {
    viewer { id name displayName }
    issue(id: $id) {
      id
      assignee { id name displayName }
      state { name type }
      team { states(first: 100) { nodes { id name type position } } }
    }
  }
  """

  @in_progress ["in progress", "in-progress", "doing", "started"]
  @done ["done", "closed", "complete", "completed"]

  @doc """
  What the tracker has now: `{:done, result, observed}` when the write is there, `{:missing, observed}` when
  Koba must send it, `{:conflict, text, observed}`, `{:blocked, text, observed}`, or `{:unavailable, text}`
  when the tracker gives no answer. Each answer of a read has the state of the tracker, also when Koba sends
  nothing, so each kind of write has its expected state (#141).
  """
  def lookup(%Write{} = write) do
    with {:ok, found} <- read(write) do
      case state(write, found) do
        :missing -> unchanged(write, found)
        {kind, value} -> {kind, value, observed(write, found)}
      end
    end
  end

  @doc "Sends the write. `{:ok, result}`, or the reason: `:lost` when nobody knows if the tracker has it."
  def deliver(%Write{} = write) do
    with {:ok, found} <- read(write) do
      case state(write, found) do
        :missing -> with {:missing, _} <- unchanged(write, found), do: send_write(write, found)
        {:done, result} -> {:ok, result}
        other -> other
      end
    end
  end

  ## The expected state

  @doc """
  The part of the tracker that a write depends on, with the time of the read. It has no sign-in and no text
  of the issue.
  """
  def observed(%Write{action: action}, %{tracker: :github} = found) do
    item = item(found)

    case action do
      "status" -> %{"issue" => found.issue["state"], "status" => item && item["status"]["name"]}
      "release" -> %{"release" => item && item["release"]["text"]}
      _ -> %{"issue" => found.issue["state"], "assigned" => mine?(found)}
    end
    |> Map.put("read_at", DateTime.to_iso8601(DateTime.utc_now(:second)))
  end

  def observed(%Write{action: action}, %{tracker: :linear, issue: issue, viewer: viewer}) do
    if action in ~w(assign unassign) do
      %{"assigned" => issue["assignee"]["id"] == viewer["id"]}
    else
      %{}
    end
    |> Map.merge(%{
      "state" => issue["state"]["name"],
      "read_at" => DateTime.to_iso8601(DateTime.utc_now(:second))
    })
  end

  # An entry without an expected state has its first read now. In each other case, the tracker must still
  # have the expected state. A change by another person is a conflict, and Koba does not overwrite it.
  defp unchanged(%Write{expected: expected} = write, found) do
    observed = observed(write, found)
    was = Map.delete(expected || %{}, "read_at")
    now = Map.delete(observed, "read_at")

    if was == %{} or was == now do
      {:missing, observed}
    else
      changes =
        for {name, value} <- Enum.sort(was), now[name] != value do
          "#{name} was #{word(value)}, and it is #{word(now[name])}"
        end

      {:conflict,
       "The tracker changed after Koba read it at #{expected["read_at"]}: #{Enum.join(changes, "; ")}."}
    end
  end

  defp word(nil), do: "empty"
  defp word(value), do: to_string(value)

  ## The read

  defp read(%Write{ticket: ticket} = write) do
    if github?(ticket), do: read_github(write), else: read_linear(write)
  end

  defp github?(ticket), do: ticket =~ ~r/\A\d+\z/

  defp read_github(write) do
    [owner, name] = String.split(write.repository, "/")
    query = if write.action in ~w(status release), do: @board, else: @issue
    variables = %{owner: owner, name: name, number: String.to_integer(write.ticket)}

    case Http.read(query, variables) do
      {:ok, %{"viewer" => viewer, "repository" => %{"issue" => %{} = issue} = repository}} ->
        {:ok, %{tracker: :github, viewer: viewer, issue: issue, boards: boards(repository)}}

      {:ok, _} ->
        {:blocked, "GitHub has no issue #{write.ticket} in #{write.repository}."}

      error ->
        failed(error)
    end
  end

  defp boards(repository),
    do: for(%{"closed" => false} = board <- repository["projectsV2"]["nodes"] || [], do: board)

  defp read_linear(write) do
    case linear(@linear, %{id: write.ticket}) do
      {:ok, %{"viewer" => viewer, "issue" => %{} = issue}} ->
        {:ok, %{tracker: :linear, viewer: viewer, issue: issue}}

      {:ok, _} ->
        {:blocked, "Linear has no issue #{write.ticket}."}

      error ->
        error
    end
  end

  ## What is there

  # After a send without an answer, the assignee that is there now is the one that Koba added.
  defp state(%Write{action: "assign", attempts: sends}, %{tracker: :github} = found) do
    if mine?(found),
      do:
        {:done,
         %{"added" => sends > 0, "account" => found.viewer["login"], "others" => others(found)}},
      else: :missing
  end

  defp state(%Write{action: "unassign"}, %{tracker: :github} = found),
    do: if(mine?(found), do: :missing, else: {:done, %{"removed" => false}})

  defp state(%Write{action: "close"}, %{tracker: :github, issue: %{"state" => "CLOSED"}}),
    do: {:done, %{"closed" => false}}

  defp state(%Write{action: "close"}, %{tracker: :github}), do: :missing

  defp state(
         %Write{action: "status", payload: %{"status" => status}},
         %{tracker: :github} = found
       ) do
    item = item(found)
    now = item && item["status"]["name"]

    cond do
      found.boards == [] ->
        {:done, %{"note" => "The repository has no board."}}

      now && same?(now, status) ->
        {:done, %{"status" => now}}

      # Work that is at its end does not go back.
      status == "In Progress" and found.issue["state"] == "CLOSED" ->
        {:conflict, "The issue is closed."}

      (status == "In Progress" and now) && same?(now, "Done") ->
        {:conflict, "The board says #{now}."}

      option(found, status) == nil ->
        {:blocked, "The board has no status #{status}."}

      true ->
        :missing
    end
  end

  defp state(%Write{action: "release"}, %{tracker: :github} = found) do
    item = item(found)
    board = board(found)

    cond do
      board == nil ->
        {:done, %{"note" => "The repository has no board."}}

      board["release"]["id"] == nil ->
        {:done, %{"note" => "The board has no field Release."}}

      board["release"]["dataType"] != "TEXT" ->
        {:blocked, "The field Release of the board is not a text."}

      # A person or an earlier run gave it. Koba never replaces it.
      item && item["release"]["text"] not in [nil, ""] ->
        {:done, %{"release" => item["release"]["text"]}}

      true ->
        :missing
    end
  end

  defp state(%Write{action: "assign", attempts: sends}, %{
         tracker: :linear,
         issue: issue,
         viewer: viewer
       }) do
    case issue["assignee"] do
      nil ->
        :missing

      %{"id" => id} = person ->
        if id == viewer["id"],
          do: {:done, %{"added" => sends > 0, "account" => person_name(viewer), "others" => []}},
          else:
            {:done,
             %{
               "added" => false,
               "others" => [person_name(person)],
               "note" =>
                 "#{person_name(person)} is the assignee, and an issue of Linear has only one. Koba did not change it."
             }}
    end
  end

  defp state(%Write{action: "unassign"}, %{tracker: :linear, issue: issue, viewer: viewer}) do
    if issue["assignee"]["id"] == viewer["id"], do: :missing, else: {:done, %{"removed" => false}}
  end

  defp state(%Write{action: action} = write, %{tracker: :linear, issue: issue})
       when action in ~w(status close) do
    type = issue["state"]["type"]
    wanted = if action == "close" or write.payload["status"] == "Done", do: :done, else: :started

    cond do
      wanted == :done and type == "completed" ->
        {:done, %{"status" => issue["state"]["name"]}}

      wanted == :done and type in ~w(canceled duplicate) ->
        {:conflict, "Linear says #{issue["state"]["name"]}."}

      wanted == :started and type in ~w(started completed canceled duplicate) ->
        {:done, %{"status" => issue["state"]["name"]}}

      true ->
        :missing
    end
  end

  defp state(%Write{action: "release"}, %{tracker: :linear}),
    do: {:done, %{"note" => "An issue of Linear has no field for the release."}}

  defp state(%Write{action: action}, _found),
    do: {:blocked, "Koba does not know the write #{action}."}

  ## The write

  defp send_write(%Write{action: "assign"}, %{tracker: :github} = found) do
    mutation =
      "mutation($id: ID!, $values: [ID!]!) { addAssigneesToAssignable(input: {assignableId: $id, assigneeIds: $values}) { clientMutationId } }"

    with :ok <- github(mutation, %{id: found.issue["id"], values: [found.viewer["id"]]}) do
      {:ok, %{"added" => true, "account" => found.viewer["login"], "others" => others(found)}}
    end
  end

  defp send_write(%Write{action: "unassign"}, %{tracker: :github} = found) do
    mutation =
      "mutation($id: ID!, $values: [ID!]!) { removeAssigneesFromAssignable(input: {assignableId: $id, assigneeIds: $values}) { clientMutationId } }"

    with :ok <- github(mutation, %{id: found.issue["id"], values: [found.viewer["id"]]}),
         do: {:ok, %{"removed" => true, "account" => found.viewer["login"]}}
  end

  defp send_write(%Write{action: "close"} = write, _found) do
    tracker = Application.get_env(:koba, :tracker_report, Planner.Tracker)

    case tracker.done(write.repository, write.ticket) do
      :ok -> {:ok, %{"closed" => true}}
      # The answer of this function does not say if the request arrived. The next look does.
      {:error, reason} -> {:lost, to_string(reason)}
    end
  end

  defp send_write(
         %Write{action: "status", payload: %{"status" => status}},
         %{tracker: :github} = found
       ) do
    board = board(found)
    option = option(found, status)

    mutation = """
    mutation($project: ID!, $item: ID!, $field: ID!, $value: String!) {
      updateProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field,
        value: {singleSelectOptionId: $value}}) { projectV2Item { id } } }
    """

    with {:ok, item} <- board_item(found, board),
         :ok <-
           github(mutation, %{
             project: board["id"],
             item: item,
             field: board["status"]["id"],
             value: option["id"]
           }),
         do: {:ok, %{"status" => option["name"]}}
  end

  defp send_write(%Write{action: "release"} = write, %{tracker: :github} = found) do
    board = board(found)

    mutation = """
    mutation($project: ID!, $item: ID!, $field: ID!, $value: String!) {
      updateProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field,
        value: {text: $value}}) { projectV2Item { id } } }
    """

    case write.payload["release"] || release(write) do
      nil ->
        {:wait, "No release has the work of this ticket yet."}

      release ->
        with {:ok, item} <- board_item(found, board),
             :ok <-
               github(mutation, %{
                 project: board["id"],
                 item: item,
                 field: board["release"]["id"],
                 value: release
               }),
             do: {:ok, %{"release" => release}}
    end
  end

  defp send_write(%Write{action: "assign"}, %{tracker: :linear, issue: issue, viewer: viewer}) do
    with :ok <- linear_update(issue["id"], %{assigneeId: viewer["id"]}),
         do: {:ok, %{"added" => true, "account" => person_name(viewer), "others" => []}}
  end

  defp send_write(%Write{action: "unassign"}, %{tracker: :linear, issue: issue}) do
    with :ok <- linear_update(issue["id"], %{assigneeId: nil}), do: {:ok, %{"removed" => true}}
  end

  defp send_write(%Write{action: action} = write, %{tracker: :linear, issue: issue})
       when action in ~w(status close) do
    type =
      if action == "close" or write.payload["status"] == "Done", do: "completed", else: "started"

    states =
      issue["team"]["states"]["nodes"]
      |> Enum.filter(&(&1["type"] == type))
      |> Enum.sort_by(& &1["position"])

    case states do
      [state | _] ->
        with :ok <- linear_update(issue["id"], %{stateId: state["id"]}),
             do: {:ok, %{"status" => state["name"]}}

      [] ->
        {:blocked, "The team in Linear has no state of the type #{type}."}
    end
  end

  ## The board

  # The board that has the issue, and then the newest open board of the repository.
  defp board(found) do
    ids = for item <- items(found), do: item["project"]["id"]
    Enum.find(found.boards, &(&1["id"] in ids)) || List.first(found.boards)
  end

  defp items(found), do: Enum.filter(found.issue["projectItems"]["nodes"] || [], & &1)

  defp item(found) do
    board = board(found)
    board && Enum.find(items(found), &(&1["project"]["id"] == board["id"]))
  end

  defp option(found, status) do
    board = board(found)
    names = if status == "Done", do: @done, else: [String.downcase(status) | @in_progress]
    options = (board && board["status"]["options"]) || []

    Enum.find(options, &same?(&1["name"], status)) ||
      Enum.find(options, &(String.downcase(&1["name"]) in names))
  end

  defp board_item(found, board) do
    case item(found) do
      %{"id" => id} ->
        {:ok, id}

      nil ->
        add = """
        mutation($project: ID!, $issue: ID!) {
          addProjectV2ItemById(input: {projectId: $project, contentId: $issue}) { item { id } } }
        """

        case Http.write(add, %{project: board["id"], issue: found.issue["id"]}) do
          {:ok, %{"addProjectV2ItemById" => %{"item" => %{"id" => id}}}} -> {:ok, id}
          {:ok, _} -> {:blocked, "GitHub did not put the issue on the board."}
          error -> failed(error)
        end
    end
  end

  # The first release tag that has a commit which names the ticket. The clone of the run has the tags.
  defp release(%Write{payload: %{"clone" => "" <> clone}, ticket: ticket}) do
    git = fn arguments -> Koba.Command.run(["git", "-C", clone | arguments], timeout: 60) end

    with {_, 0} <- git.(["fetch", "--quiet", "--tags", "origin"]),
         {commits, 0} <-
           git.([
             "log",
             "--remotes=origin",
             "--format=%H",
             "-E",
             "--grep",
             "#" <> ticket <> "([^0-9]|$)"
           ]),
         [_ | _] = commits <- String.split(commits, "\n", trim: true),
         {tags, 0} <-
           git.(["tag", "--sort=creatordate", "--contains", List.last(commits)]),
         [tag | _] <- String.split(tags, "\n", trim: true) do
      tag
    else
      _ -> nil
    end
  end

  defp release(_write), do: nil

  ## Small parts

  defp logins(found),
    do: for(%{"login" => login} <- found.issue["assignees"]["nodes"] || [], do: login)

  defp mine?(found), do: found.viewer["login"] in logins(found)
  defp others(found), do: logins(found) -- [found.viewer["login"]]
  defp same?(one, other), do: String.downcase(one) == String.downcase(other)
  defp person_name(person), do: person["displayName"] || person["name"]

  defp github(mutation, variables) do
    case Http.write(mutation, variables) do
      {:ok, _data} -> :ok
      error -> failed(error)
    end
  end

  defp failed({:refused, text}), do: {:blocked, text}
  defp failed({:lost, text}), do: {:unavailable, text}

  # The limit of requests ends by itself. A missing right or a bad sign-in does not.
  defp failed({:stop, text}),
    do:
      if(text =~ ~r/rate limit|more requests/i, do: {:unavailable, text}, else: {:blocked, text})

  defp linear_update(id, input) do
    mutation =
      "mutation($id: String!, $input: IssueUpdateInput!) { issueUpdate(id: $id, input: $input) { success } }"

    case linear(mutation, %{id: id, input: input}, false) do
      {:ok, %{"issueUpdate" => %{"success" => true}}} -> :ok
      {:ok, _} -> {:blocked, "Linear did not change the issue."}
      {:unavailable, text} -> {:lost, text}
      error -> error
    end
  end

  defp linear(query, variables, retry \\ :transient) do
    options = Application.get_env(:koba, :tracker_options)

    cond do
      options == nil and Application.get_env(:koba, :upkeep_closed, false) ->
        {:blocked, "A test must not ask the real Linear"}

      key = Linear.Client.key(Workspace.config()["linear"]["workspace"]) ->
        [
          url: Koba.Outside.url(:linear),
          headers: [authorization: key],
          user_agent: "koba",
          receive_timeout: 30_000,
          retry: retry
        ]
        |> Keyword.merge(options || [])
        |> Koba.Outside.new()
        |> Req.post(json: %{query: query, variables: variables})
        |> case do
          {:ok, %{body: %{"errors" => [%{"message" => message} | _]}}} ->
            {:blocked, "Linear: #{message}"}

          {:ok, %{status: 200, body: %{"data" => %{} = data}}} ->
            {:ok, data}

          {:ok, %{status: status}} when status in [401, 403] ->
            {:blocked, "Linear refuses the key of Koba (HTTP #{status})."}

          {:ok, %{status: status}} ->
            {:unavailable, "Linear gave no good answer (HTTP #{status})."}

          {:error, error} ->
            {:unavailable, "Linear did not answer: #{Exception.message(error)}"}
        end

      true ->
        {:blocked, "Koba has no key for Linear."}
    end
  end
end
