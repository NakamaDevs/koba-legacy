defmodule Koba.Upkeep.Fill do
  @moduledoc """
  Fills in what is missing on the issues of a repository of GitHub: the type, and the assignee of a finished
  issue. See issue 49, and decision 30 of `docs/specs/k44-keep-the-board-current.md`.

  - It only adds. It never removes or replaces a type or an assignee that a person gave.
  - It uses only the types that the repository has.
  - The type comes from a label that names it. The assignee of a finished issue comes from evidence: the author
    of the pull request or the commit that closed it. When an agent of Koba did the work, it is the owner. Two
    possible persons, or no evidence, is a question in the list and no change.
  - The first run of a repository shows all changes and writes nothing. The owner accepts all, or takes some
    out. After that, the sure changes go by themselves, and the others stay in the list.
  - A dry run writes nothing. "Take back" removes exactly what a run added.
  - The text of an issue is data. No model reads it here.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo
  alias Koba.Upkeep.{FillChange, FillRun, Http}

  @fields """
  id number title url state
  issueType { id name }
  labels(first: 50) { nodes { name } }
  assignees(first: 10) { nodes { id login } }
  """

  @closer """
  timelineItems(last: 5, itemTypes: [CLOSED_EVENT]) { nodes { ... on ClosedEvent { closer {
    __typename
    ... on PullRequest { number author { login ... on User { id } } }
    ... on Commit { author { user { id login } } }
  } } } }
  """

  @query """
  query FillIssues($owner: String!, $name: String!) {
    viewer { id login }
    repository(owner: $owner, name: $name) {
      issueTypes(first: 30) { nodes { id name isEnabled } }
      open: issues(first: 100, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { #{@fields} } }
      closed: issues(first: 100, states: CLOSED, orderBy: {field: UPDATED_AT, direction: DESC}) {
        nodes { #{@fields} stateReason #{@closer} }
      }
    }
  }
  """

  # The words of a label that name a type. Only a type that the repository has gets a change.
  @types [
    {~w(bug defect regression), ~w(bug defect)},
    {~w(feature enhancement), ~w(feature enhancement)},
    {~w(task chore docs documentation maintenance refactor test tests ci build), ~w(task chore)}
  ]

  @topic "field_fills"
  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :field_fills)

  @doc "The repositories that this task can read: each one of Koba that has issues on GitHub."
  def repositories do
    config = Koba.Workspace.config()
    for name <- Koba.Observer.names(), Koba.Config.github_issues?(config, name), do: name
  end

  @doc "The newest runs of a repository, with their changes."
  def runs(repository, limit \\ 10) do
    Repo.all(
      from r in FillRun,
        where: r.repository == ^key(repository),
        order_by: [desc: r.id],
        limit: ^limit,
        preload: :changes
    )
  end

  @doc "If the owner accepted a run of this repository. Then the sure changes go by themselves."
  def accepted?(repository) do
    Repo.exists?(
      from r in FillRun, where: r.repository == ^key(repository) and not is_nil(r.accepted_at)
    )
  end

  @doc """
  Reads the issues and saves the list of changes. With `dry: true`, or before the first accepted run, it
  writes nothing to GitHub. After the first accepted run, the sure changes go by themselves.
  """
  def run(repository, options \\ []) do
    dry? = Keyword.get(options, :dry, false)
    now = DateTime.utc_now(:second)

    case read(repository) do
      {:ok, source} ->
        rows = source |> propose(repository) |> Enum.reject(&decided?(repository, &1))
        by_itself? = not dry? and accepted?(repository)

        run =
          Repo.insert!(%FillRun{
            repository: key(repository),
            dry: dry?,
            by_itself: by_itself?,
            started_at: now
          })

        for row <- rows,
            do:
              Repo.insert!(
                struct!(
                  FillChange,
                  Map.merge(row, %{run_id: run.id, repository: key(repository)})
                )
              )

        run = if by_itself?, do: apply_changes(run, []), else: run
        broadcast()
        {:ok, Repo.preload(run, :changes, force: true)}

      {:error, text} ->
        run =
          Repo.insert!(%FillRun{
            repository: key(repository),
            state: "failed",
            dry: dry?,
            error: text,
            started_at: now
          })

        broadcast()
        {:error, text, run}
    end
  end

  @doc """
  The owner accepts a list: each sure change goes to GitHub, without the ones whose IDs are in `without`. These
  go to "left out", and no later run proposes them again. A dry run and a run that already wrote change nothing.
  """
  def accept(run_id, without \\ []) do
    case Repo.get(FillRun, run_id) do
      %FillRun{state: "preview", dry: false} = run ->
        run = apply_changes(run, without)
        broadcast()
        {:ok, Repo.preload(run, :changes, force: true)}

      %FillRun{dry: true} ->
        {:error, "This was a dry run. It writes nothing. Start a run without \"dry\"."}

      %FillRun{} ->
        {:error, "This run is not open."}

      nil ->
        {:error, "Koba does not know this run."}
    end
  end

  @doc "The owner takes one change out of a list that is open. No later run proposes it again."
  def leave_out(change_id) do
    case Repo.get(FillChange, change_id) |> Repo.preload(:run) do
      %FillChange{state: state, run: %FillRun{state: "preview"}} = change
      when state in ["proposed", "question"] ->
        change = save(change, state: "left_out")
        broadcast()
        {:ok, change}

      %FillChange{} ->
        {:error, "This change is not open."}

      nil ->
        {:error, "Koba does not know this change."}
    end
  end

  @doc "Takes back exactly what a run added. A field that a person changed after the run stays."
  def take_back(run_id) do
    case Repo.get(FillRun, run_id) |> Repo.preload(:changes) do
      %FillRun{state: "done"} = run ->
        for %{state: "changed"} = change <- run.changes do
          case back(change) do
            :ok -> save(change, state: "back", note: nil)
            {:stays, text} -> save(change, note: text)
            {:error, text} -> save(change, note: "Koba could not take it back: #{text}")
          end
        end

        run = save(run, state: "back", back_at: DateTime.utc_now(:second))
        broadcast()
        {:ok, Repo.preload(run, :changes, force: true)}

      %FillRun{} ->
        {:error, "This run changed nothing that Koba can take back."}

      nil ->
        {:error, "Koba does not know this run."}
    end
  end

  ## The read

  defp read(repository) do
    [owner, name] = String.split(repository, "/")

    case Http.read(@query, %{owner: owner, name: name}) do
      {:ok, %{"viewer" => viewer, "repository" => %{} = found}} ->
        {:ok,
         %{
           viewer: viewer,
           types: for(%{"isEnabled" => true} = type <- nodes(found["issueTypes"]), do: type),
           open: nodes(found["open"]),
           closed: nodes(found["closed"])
         }}

      {:ok, _} ->
        {:error, "GitHub has no repository #{repository}."}

      {_kind, text} ->
        {:error, text}
    end
  end

  defp nodes(nil), do: []
  defp nodes(%{"nodes" => nodes}), do: Enum.reject(nodes || [], &is_nil/1)

  ## The changes

  @doc false
  def propose(source, repository) do
    types =
      for issue <- source.open ++ source.closed,
          issue["issueType"] == nil,
          row <- type(issue, source.types),
          do: row

    assignees =
      for issue <- source.closed,
          nodes(issue["assignees"]) == [],
          issue["stateReason"] in [nil, "COMPLETED"],
          do: assignee(issue, source.viewer, repository)

    types ++ assignees
  end

  defp row(issue, field, fields) do
    Map.merge(
      %{
        item: issue["id"],
        number: issue["number"],
        title: issue["title"],
        url: issue["url"],
        field: field,
        value: nil,
        value_id: nil,
        sure: false,
        state: "question",
        reason: nil
      },
      fields
    )
  end

  # A repository without types gets no row: Koba uses only the words that exist.
  defp type(_issue, []), do: []

  defp type(issue, types) do
    labels = for label <- nodes(issue["labels"]), do: String.downcase(label["name"])

    found =
      for {words, names} <- @types,
          label = Enum.find(labels, &word?(&1, words)),
          type = Enum.find(types, &(String.downcase(&1["name"]) in names)),
          do: {type, label}

    case Enum.uniq_by(found, fn {type, _} -> type["id"] end) do
      [{type, label}] ->
        [
          row(issue, "type", %{
            value: type["name"],
            value_id: type["id"],
            sure: true,
            state: "proposed",
            reason: "The label #{label} names this type."
          })
        ]

      [] ->
        [row(issue, "type", %{reason: "It has no type, and no label names one."})]

      many ->
        names = Enum.map_join(many, " and ", fn {type, _} -> type["name"] end)
        [row(issue, "type", %{reason: "It has no type, and its labels name #{names}."})]
    end
  end

  # The label is the word, or it has the word as a part: "bug", "type: bug", "kind/bug".
  defp word?(label, words),
    do: Enum.any?(String.split(label, ~r/[^a-z]+/, trim: true), &(&1 in words))

  defp assignee(issue, viewer, repository) do
    people =
      for %{"closer" => %{} = closer} <- nodes(issue["timelineItems"]),
          person <- [closer["author"]["user"] || closer["author"]],
          is_binary(person["id"]) and is_binary(person["login"]),
          uniq: true,
          do: {person["id"], person["login"]}

    run? = Koba.Work.runs(repository, issue["number"]) != []

    case people do
      [{id, login}] ->
        row(issue, "assignee", %{
          value: login,
          value_id: id,
          sure: true,
          state: "proposed",
          reason: "#{login} wrote the pull request or the commit that closed it."
        })

      [] when run? ->
        row(issue, "assignee", %{
          value: viewer["login"],
          value_id: viewer["id"],
          sure: true,
          state: "proposed",
          reason: "An agent of Koba did the work, and #{viewer["login"]} started it."
        })

      [] ->
        row(issue, "assignee", %{
          reason: "It is finished without an assignee, and no commit or pull request closed it."
        })

      many ->
        names = Enum.map_join(many, " and ", &elem(&1, 1))

        row(issue, "assignee", %{
          reason: "It is finished without an assignee, and #{names} are possible."
        })
    end
  end

  # The owner took this change out, or Koba took it back. No later run proposes it again.
  defp decided?(repository, row) do
    Repo.exists?(
      from c in FillChange,
        where:
          c.repository == ^key(repository) and c.item == ^row.item and c.field == ^row.field and
            c.state in ["left_out", "back"]
    )
  end

  ## The write

  defp apply_changes(run, without) do
    run = Repo.preload(run, :changes, force: true)

    for change <- run.changes, change.state == "proposed" do
      cond do
        change.id in without -> save(change, state: "left_out")
        not change.sure -> :ok
        true -> write(change)
      end
    end

    save(run,
      state: "done",
      accepted_at: run.accepted_at || if(run.by_itself, do: nil, else: DateTime.utc_now(:second))
    )
  end

  defp write(change) do
    # The issue again, directly before the write: a field that a person filled in stays.
    case now(change) do
      {:ok, %{type: nil}} when change.field == "type" ->
        mutation =
          "mutation($id: ID!, $type: ID) { updateIssue(input: {id: $id, issueTypeId: $type}) { issue { id } } }"

        done(change, Http.write(mutation, %{id: change.item, type: change.value_id}))

      {:ok, %{assignees: []}} when change.field == "assignee" ->
        mutation =
          "mutation($id: ID!, $values: [ID!]!) { addAssigneesToAssignable(input: {assignableId: $id, assigneeIds: $values}) { clientMutationId } }"

        done(change, Http.write(mutation, %{id: change.item, values: [change.value_id]}))

      {:ok, _} ->
        save(change, state: "left_out", note: "A person filled in this field in the meantime.")

      {:error, text} ->
        save(change, state: "failed", note: text)
    end
  end

  defp done(change, {:ok, _}), do: save(change, state: "changed", note: nil)
  defp done(change, {_kind, text}), do: save(change, state: "failed", note: text)

  defp back(%{field: "type"} = change) do
    with {:ok, %{type: type}} <- now(change) do
      if type == change.value_id do
        mutation =
          "mutation($id: ID!, $type: ID) { updateIssue(input: {id: $id, issueTypeId: $type}) { issue { id } } }"

        result(Http.write(mutation, %{id: change.item, type: nil}))
      else
        {:stays, "The type is different now, so it stays."}
      end
    end
  end

  defp back(%{field: "assignee"} = change) do
    with {:ok, %{assignees: assignees}} <- now(change) do
      if change.value_id in assignees do
        mutation =
          "mutation($id: ID!, $values: [ID!]!) { removeAssigneesFromAssignable(input: {assignableId: $id, assigneeIds: $values}) { clientMutationId } }"

        result(Http.write(mutation, %{id: change.item, values: [change.value_id]}))
      else
        {:stays, "This account is not an assignee now."}
      end
    end
  end

  defp result({:ok, _}), do: :ok
  defp result({_kind, text}), do: {:error, text}

  defp now(change) do
    query =
      "query FillIssue($id: ID!) { node(id: $id) { ... on Issue { issueType { id } assignees(first: 10) { nodes { id } } } } }"

    case Http.read(query, %{id: change.item}) do
      {:ok, %{"node" => %{} = issue}} ->
        {:ok,
         %{
           type: issue["issueType"]["id"],
           assignees: for(a <- nodes(issue["assignees"]), do: a["id"])
         }}

      {:ok, _} ->
        {:error, "GitHub does not have this issue any more."}

      {_kind, text} ->
        {:error, text}
    end
  end

  defp save(record, changes), do: record |> Ecto.Changeset.change(changes) |> Repo.update!()
  defp key(repository), do: String.downcase(repository)

  @doc "The words of the state of a change."
  def words("proposed"), do: "Proposed"
  def words("question"), do: "Question for you"
  def words("left_out"), do: "Left out"
  def words("changed"), do: "Changed"
  def words("failed"), do: "Failed"
  def words("back"), do: "Taken back"
end
