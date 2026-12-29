defmodule Koba.Inbox.Desk do
  @moduledoc """
  The inbox of each workspace: its sources, its rules, and the items that Koba made from messages and
  findings. See #143.

  Each function takes the workspace, and reads and writes only rows of this workspace. So an item, a rule, or
  a source of one workspace never shows in another one, also when two workspaces have similar names. Koba
  makes a ticket by itself only when one rule of the owner says so. Each other item waits in the inbox.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Inbox.{Adapter, Extract, Item, Rule, Source}
  alias Koba.Planner
  alias Koba.{Repo, Triage, Workspace}
  alias Koba.Workspaces.Registry

  @root "root"
  @topic "inbox"
  @actions ~w(ticket draft inbox)

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :inbox_changed)

  def actions, do: @actions

  ## The workspaces

  @doc "The workspaces of this Koba: the one of `koba.json`, and the ones of the registry. Each has an ID."
  def workspaces do
    [%{id: @root, name: "This workspace (koba.json)"}] ++
      for workspace <- registry()["workspaces"] || [],
          do: %{id: workspace["id"], name: "#{workspace["name"]} (#{workspace["id"]})"}
  end

  def workspace?(id), do: Enum.any?(workspaces(), &(&1.id == id))

  @doc "The repositories of a workspace. A rule and a route can name only one of them."
  def repositories(@root),
    do: for(entry <- Workspace.config()["repositories"] || [], do: entry["repository"])

  def repositories(id) do
    case Registry.pin(registry(), id) do
      {:ok, snapshot} -> for entry <- snapshot.repositories, do: entry["repository"]
      _ -> []
    end
  end

  defp registry do
    path = Registry.path(Application.fetch_env!(:koba, :workspace))

    case Registry.load(path) do
      {:ok, registry} -> registry
      _ -> %{}
    end
  end

  ## The sources

  def sources(workspace),
    do: Repo.all(from s in Source, where: s.workspace_id == ^workspace, order_by: s.name)

  def source(workspace, id),
    do: Repo.one(from s in Source, where: s.id == ^id and s.workspace_id == ^workspace)

  @doc "Adds a source. `secret_name` is the name of a variable of the environment, and not a key."
  def add_source(workspace, kind, name, settings, secret_name) do
    name = Extract.title(name) |> String.slice(0, 60)
    secret = String.trim(to_string(secret_name))
    known = for {field, _text} <- Adapter.fields(kind), do: field

    cond do
      not workspace?(workspace) ->
        {:error, "Koba does not know this workspace"}

      kind not in Adapter.kinds() ->
        {:error, "Koba does not know this kind of source"}

      secret != "" and not (secret =~ ~r/\A[A-Z][A-Z0-9_]{2,60}\z/) ->
        {:error, "Give the name of a variable, such as SLACK_TOKEN. Do not give the key."}

      true ->
        row = %{
          workspace_id: workspace,
          kind: kind,
          name: name,
          settings: Map.take(settings, known ++ ["address"]),
          secret_name: if(secret != "", do: secret),
          state: "on",
          inserted_at: now()
        }

        case Repo.insert_all(Source, [row], on_conflict: :nothing) do
          {1, _} ->
            broadcast()
            :ok

          _ ->
            {:error, "This workspace has a source with this name already"}
        end
    end
  end

  def remove_source(workspace, id) do
    Repo.delete_all(from s in Source, where: s.id == ^id and s.workspace_id == ^workspace)
    broadcast()
  end

  @doc "Turns a source on or off. On also starts the reads of a source with revoked access again."
  def turn_source(workspace, id, on?) do
    Repo.update_all(from(s in Source, where: s.id == ^id and s.workspace_id == ^workspace),
      set: [state: if(on?, do: "on", else: "off"), error: nil]
    )

    broadcast()
  end

  ## The rules

  def rules(workspace),
    do: Repo.all(from r in Rule, where: r.workspace_id == ^workspace, order_by: r.id)

  @doc "Adds a rule. The repository must be one of the same workspace."
  def add_rule(workspace, fields) do
    repository =
      Enum.find(repositories(workspace), &(String.downcase(&1) == down(fields["repository"])))

    source =
      with {id, ""} <- Integer.parse(to_string(fields["source"])), do: source(workspace, id)

    cond do
      repository == nil ->
        {:error, "Select a repository of this workspace"}

      fields["action"] not in @actions ->
        {:error, "Select what Koba does"}

      true ->
        Repo.insert!(%Rule{
          workspace_id: workspace,
          source_id: if(match?(%Source{}, source), do: source.id),
          words: fields["words"] |> to_string() |> String.trim() |> String.slice(0, 200),
          sender: fields["sender"] |> to_string() |> String.trim() |> String.slice(0, 60),
          repository: repository,
          action: fields["action"],
          inserted_at: now()
        })

        broadcast()
        :ok
    end
  end

  def remove_rule(workspace, id) do
    Repo.delete_all(from r in Rule, where: r.id == ^id and r.workspace_id == ^workspace)
    broadcast()
  end

  ## The reads

  @doc """
  What a read of this source gives now, and what Koba would do with each message. This writes nothing, in
  Koba and in the source.
  """
  def preview(workspace, id) do
    with %Source{} = source <- source(workspace, id) || {:error, "Koba does not have this source"},
         {:ok, messages} <- Adapter.read(source) do
      rules = rules(workspace)
      repositories = repositories(workspace)
      {:ok, for(message <- messages, do: decide(source, message, rules, repositories))}
    else
      {:error, :revoked} -> {:error, "The source took the access of Koba away"}
      {:error, text} -> {:error, text}
    end
  end

  @doc "Reads each source that is on. `Koba.Inbox.Poller` calls it."
  def read_all do
    for source <- Repo.all(from s in Source, where: s.state == "on", order_by: s.id),
        do: read(source.workspace_id, source.id)

    :ok
  end

  @doc "Reads one source, and keeps what is new. Gives the number of the new items."
  def read(workspace, id) do
    with %Source{state: "on"} = source <-
           source(workspace, id) || {:error, "Koba does not have this source"},
         {:ok, messages} <- Adapter.read(source) do
      rules = rules(workspace)
      repositories = repositories(workspace)
      new = Enum.count(messages, &(keep(decide(source, &1, rules, repositories)) == :new))
      mark(source, state: "on", error: nil)
      {:ok, new}
    else
      %Source{} ->
        {:error, "This source is off"}

      # Koba stops, and asks this source again only after the owner turned it on.
      {:error, :revoked} ->
        source = source(workspace, id)
        mark(source, state: "revoked", error: "The source took the access of Koba away")
        {:error, "The source took the access of Koba away"}

      {:error, text} ->
        if source = source(workspace, id), do: mark(source, error: text)
        {:error, text}
    end
  end

  defp mark(source, fields) do
    Repo.update_all(from(s in Source, where: s.id == ^source.id),
      set: Keyword.merge([read_at: now()], fields)
    )

    broadcast()
  end

  # What Koba does with a message: the fields of the item, and the rule that decided.
  defp decide(source, message, rules, repositories) do
    fields = Extract.fields(message, repositories)
    text = String.downcase("#{message[:title]}\n#{message[:text]}")

    matching =
      for rule <- rules,
          rule.source_id in [nil, source.id],
          words?(rule.words, text),
          rule.sender == "" or down(rule.sender) == down(message[:sender]),
          do: rule

    {repository, action, reason} =
      case Enum.uniq_by(matching, &down(&1.repository)) do
        [] when fields.repository != nil ->
          {fields.repository, "inbox",
           "The message names this repository, and no rule says what to do"}

        [] ->
          {nil, "inbox", "No rule matches, and the message names no repository"}

        [rule] ->
          {rule.repository, rule.action,
           if(rule.action == "inbox", do: "A rule keeps it for you")}

        _many ->
          {nil, "inbox", "Rules for different repositories match"}
      end

    %{
      source: source,
      reference: to_string(message[:reference]),
      title: fields.title,
      owner: fields.owner,
      severity: fields.severity,
      deadline: fields.deadline,
      repository: repository,
      action: action,
      reason: reason,
      fingerprint: Triage.Event.fingerprint(source.workspace_id, fields.title),
      version: version(message)
    }
  end

  defp words?(words, text),
    do: words |> String.downcase() |> String.split(" ", trim: true) |> Enum.all?(&(text =~ &1))

  defp version(message) do
    :crypto.hash(:sha256, "#{message[:title]}\0#{message[:text]}")
    |> Base.encode16(case: :lower)
    |> binary_part(0, 24)
  end

  # A second read of the same message changes nothing. An edit changes the item. A message about the same
  # problem adds to the item that the workspace has.
  defp keep(decision) do
    %{source: source, reference: reference} = decision
    now = now()

    same =
      Repo.one(from i in Item, where: i.source_id == ^source.id and i.reference == ^reference)

    related =
      Repo.one(
        from i in Item,
          where:
            i.workspace_id == ^source.workspace_id and i.fingerprint == ^decision.fingerprint and
              i.state != "dismissed",
          order_by: i.id,
          limit: 1
      )

    cond do
      same != nil and same.version == decision.version ->
        :same

      same != nil ->
        fields = Map.take(decision, [:title, :owner, :severity, :deadline, :version])

        Repo.update_all(from(i in Item, where: i.id == ^same.id),
          set: Map.to_list(fields) ++ [last_at: now]
        )

        broadcast()
        :edited

      related != nil and reference in related.related ->
        :same

      related != nil ->
        Repo.update_all(from(i in Item, where: i.id == ^related.id),
          inc: [count: 1],
          push: [related: reference],
          set: [last_at: now]
        )

        broadcast()
        :related

      true ->
        item =
          Repo.insert!(%Item{
            workspace_id: source.workspace_id,
            source_id: source.id,
            reference: reference,
            fingerprint: decision.fingerprint,
            version: decision.version,
            title: decision.title,
            owner: decision.owner,
            severity: decision.severity,
            deadline: decision.deadline,
            repository: decision.repository,
            state: if(decision.repository, do: "proposed", else: "inbox"),
            reason: decision.reason,
            first_at: now,
            last_at: now
          })

        # Only a rule of the owner starts a write.
        case decision.action do
          "ticket" -> ticket(item.workspace_id, item.id)
          "draft" -> draft(item.workspace_id, item.id)
          _ -> :ok
        end

        broadcast()
        :new
    end
  end

  ## The items

  @doc "The items of a workspace, the ones that wait first, then the worst first."
  def items(workspace, limit \\ 200) do
    Repo.all(
      from i in Item,
        where: i.workspace_id == ^workspace,
        order_by: [
          asc:
            fragment("array_position(ARRAY['inbox','proposed','ticket','dismissed'], ?)", i.state),
          asc: fragment("array_position(ARRAY['critical','high','medium','low'], ?)", i.severity),
          desc: i.last_at
        ],
        limit: ^limit,
        preload: :source
    )
  end

  def waiting(workspace),
    do:
      Repo.aggregate(
        from(i in Item, where: i.workspace_id == ^workspace and i.state in ["inbox", "proposed"]),
        :count
      )

  def item(workspace, id),
    do:
      Repo.one(
        from i in Item, where: i.id == ^id and i.workspace_id == ^workspace, preload: :source
      )

  @doc "The owner selects the repository of an item. It must be one of the same workspace."
  def route(workspace, id, repository) do
    known = Enum.find(repositories(workspace), &(String.downcase(&1) == down(repository)))

    cond do
      item(workspace, id) == nil -> {:error, "Koba does not have this item"}
      known == nil -> {:error, "Select a repository of this workspace"}
      true -> set(workspace, id, repository: known, state: "proposed", reason: nil)
    end
  end

  def dismiss(workspace, id), do: set(workspace, id, state: "dismissed")
  def restore(workspace, id), do: set(workspace, id, state: "inbox", reason: "You put it back")

  defp set(workspace, id, fields) do
    Repo.update_all(from(i in Item, where: i.id == ^id and i.workspace_id == ^workspace),
      set: fields
    )

    broadcast()
    :ok
  end

  @doc "Makes the draft of the ticket of an item, for the page Plan. A second call gives the same draft."
  def draft(workspace, id) do
    with %Item{repository: "" <> _} = item <-
           item(workspace, id) || {:error, "Koba does not have this item"},
         {:ok, plan, _new} <- Planner.Source.draft(source_of(item)) do
      {:ok, plan}
    else
      %Item{} -> {:error, "Select the repository first"}
      {:error, text} -> {:error, text}
    end
  end

  @doc "Makes the ticket of an item in the backlog of its repository, or gives the one that exists."
  def ticket(workspace, id) do
    with {:ok, plan} <- draft(workspace, id),
         {:ok, made} <- create(plan) do
      set(workspace, id, state: "ticket", reason: nil)
      {:ok, made}
    end
  end

  defp create(plan) do
    item = Planner.Source.item(plan)
    target = Planner.Source.target(plan)

    cond do
      item == nil ->
        {:error, "The draft of this item is gone. Close its plan, and try again."}

      item.state in ["backlog", "todo"] ->
        {:ok, item}

      item.state != "draft" ->
        {:error, item.error || "Koba makes the ticket now"}

      target == nil ->
        {:error, "The repository has no tracker in koba.json"}

      true ->
        with :ok <- Planner.create(item, target, "backlog"), do: {:ok, Planner.item(item.id)}
    end
  end

  # The draft has what the program read, and the reference. The body of the message stays in its source. A
  # public repository gets no title of the message.
  defp source_of(item) do
    public? = Workspace.public?(item.repository)
    kind = item.source.kind

    %{
      key: Item.key(item),
      kind: "inbox",
      repository: item.repository,
      title: if(public?, do: "Work from a #{kind} message", else: item.title),
      text:
        Enum.join(
          [
            "Koba read this from a #{kind} source #{times(item.count)}.",
            "Severity: #{item.severity}",
            item.deadline && "Deadline: #{Date.to_iso8601(item.deadline)}",
            item.owner && not public? && "Owner: #{item.owner}",
            "The original stays in its source. Open the inbox of Koba to see its reference."
          ]
          |> Enum.filter(& &1),
          "\n"
        ),
      time: item.last_at,
      evidence: "",
      path: "/inbox?workspace=#{URI.encode_www_form(item.workspace_id)}"
    }
  end

  defp times(1), do: "one time"
  defp times(count), do: "#{count} times"

  defp down(text), do: text |> to_string() |> String.downcase()
  defp now, do: DateTime.utc_now(:second)
end
