defmodule Koba.Projects.Setup do
  @moduledoc """
  Fills the gaps of a project, and sets up a new one. See issue 94.

  `plan/1` gives the exact text and place of each action, and writes nothing. `run/2` does one action, and
  only a click of the owner on the page calls it. No agent, and no address of the API, calls it. A server
  refuses each action.

  Each action has a fixed key from its kind, its repository, and its name. So a second click makes nothing
  new. An action that failed can start again. When Koba does not know the result, the action is "unsure":
  Koba does not try again, and the owner looks and says what is there.

  What this module writes: a project in Linear (`projectCreate`), an issue on GitHub, a thread in Discord, and
  `koba.json`. Koba makes the thread with its bot (`Koba.Projects.Threads`). Without the token of the bot, or
  without its permission, the thread is the work of a person, so it gets a draft of a ticket.
  """
  use Ecto.Schema

  import Ecto.Query, only: [from: 2]

  alias Koba.{Config, Linear, Repo, ServerMode, Workspace}
  alias Koba.Planner.Tracker
  alias Koba.Projects.{ConfigFile, Drafts, Threads}
  alias Koba.Tasks.Publisher

  @refusal "A server sets up no project. Use Koba on your computer."
  @kinds ~w(config linear github_issue discord)

  schema "project_actions" do
    field :key, :string
    field :kind, :string
    field :repository, :string
    field :name, :string
    # "writes", "done", "failed", or "unsure"
    field :state, :string
    field :input, :map, default: %{}
    field :result, :map, default: %{}
    field :error, :string
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
  end

  def kinds, do: @kinds
  def refusal, do: @refusal

  @doc "The actions of a repository that Koba started, the newest first."
  def actions(repository) do
    name = String.downcase(repository)

    Repo.all(
      from a in __MODULE__,
        where: fragment("lower(?)", a.repository) == ^name,
        order_by: [desc: a.id]
    )
  end

  @doc "Koba ended while an action wrote. The result is not known."
  def recover do
    Repo.update_all(from(a in __MODULE__, where: a.state == "writes"),
      set: [
        state: "unsure",
        error:
          "Koba started again while this action wrote. Look if it is there before you try again."
      ]
    )

    :ok
  end

  ## The preview

  @doc """
  Checks the form, and gives one step for each item: what Koba will write, and where. `fields` has `name`,
  `purpose`, `repository`, `team`, and `items` with the kinds that are on. It makes no request that writes.
  It reads Linear to look for a project with the same name.
  """
  def plan(fields) do
    name = String.trim(fields["name"] || "")
    repository = String.trim(fields["repository"] || "")
    purpose = String.trim(fields["purpose"] || "")
    on = for kind <- @kinds, (fields["items"] || %{})[kind] in ["true", true], do: kind

    cond do
      ServerMode.on?() ->
        {:error, @refusal}

      name == "" or String.length(name) > 80 ->
        {:error, "The project needs a name with 80 characters at most"}

      not (repository =~ ~r{\A[\w.-]+/[\w.-]+\z}) ->
        {:error, "Write the repository as owner/name"}

      String.length(purpose) > 2_000 ->
        {:error, "The purpose can have 2,000 characters at most"}

      true ->
        input = %{
          "name" => name,
          "repository" => repository,
          "purpose" => purpose,
          "team" => String.trim(fields["team"] || ""),
          "off" => @kinds -- on
        }

        config = Workspace.config()
        {:ok, %{input: input, steps: Enum.map(@kinds, &step(&1, &1 in on, input, config))}}
    end
  end

  defp step(kind, on?, input, config) do
    key = key(kind, input["repository"], input["name"])
    action = Repo.get_by(__MODULE__, key: key)

    base = %{
      kind: kind,
      key: key,
      on?: on?,
      action: action,
      title: title(kind),
      person?: false,
      public?: false,
      # The thing is in koba.json already, so there is nothing to make.
      there?: false,
      note: nil,
      existing: nil,
      problem: nil,
      place: nil,
      text: nil
    }

    if on?, do: Map.merge(base, preview(kind, input, config)), else: base
  end

  defp title("config"), do: "Add the project to koba.json"
  defp title("linear"), do: "Make a project in Linear"
  defp title("github_issue"), do: "Make the first issue on GitHub"
  defp title("discord"), do: "Make a thread in Discord"

  defp preview("config", input, config) do
    entry = entry(input, config)
    path = Workspace.config_path()

    %{
      place: path,
      text: Jason.encode!(Jason.OrderedObject.new(Enum.sort(entry)), pretty: true),
      problem:
        if(Workspace.config_text(),
          do: "The projects come from KOBA_CONFIG_JSON, so there is no file to write."
        )
    }
  end

  defp preview("linear", input, config) do
    team = team(input, config)
    workspace = config["linear"]["workspace"]

    found =
      case Linear.Client.key(workspace) do
        nil -> {:error, "Koba has no key for Linear"}
        key -> Linear.Client.projects(key: key)
      end

    same = fn project ->
      String.downcase(project["name"] || "") == String.downcase(input["name"])
    end

    case found do
      {:ok, projects} ->
        %{
          place: "Linear#{workspace && ", workspace " <> workspace}, team #{team || "?"}",
          text: "Name: #{input["name"]}\nDescription: #{description(input)}",
          existing:
            with(%{} = project <- Enum.find(projects, same), do: Map.take(project, ~w(id name))),
          problem:
            if(team == nil,
              do: "koba.json has no team of Linear, so write the key of a team in the form."
            )
        }

      {:error, reason} ->
        %{
          place: "Linear",
          text: "Name: #{input["name"]}",
          problem:
            "Koba cannot look for a project with this name: #{inspect(reason)}. It makes no project before it can look."
        }
    end
  end

  defp preview("github_issue", input, _config) do
    %{
      place: "https://github.com/#{input["repository"]}/issues",
      text: "Title: #{issue_title(input)}\n\n#{issue_body(input)}",
      public?: Workspace.public?(input["repository"])
    }
  end

  defp preview("discord", input, config) do
    known = thread(config, input)

    case known || Threads.look(config, input["name"]) do
      %{} ->
        %{
          there?: true,
          place: "discord.threads in koba.json",
          text: "Name: #{known["name"]}",
          existing: known
        }

      {:ok, place} ->
        %{
          place:
            "Discord, server #{config["discord"]["guild"]}, channel " <>
              "#{place.channel_name || place.channel}",
          text:
            "Name: #{input["name"]}" <>
              if(place.forum?, do: "\nFirst message: #{thread_message(input)}", else: ""),
          existing: place.existing,
          note:
            "After that, add the thread to the destinations of Oshaberi. Then Koba can send a message to it."
        }

      {:person, reason} ->
        %{
          person?: true,
          place: "The planner of Koba, for #{input["repository"]}",
          text: "Title: #{thread_title(input)}\n\n#{thread_spec(input, config)}",
          note: reason <> "."
        }

      {:error, reason} ->
        %{
          place: "Discord",
          text: "Name: #{input["name"]}",
          problem:
            "Koba cannot look for a thread with this name: #{reason}. It makes no thread before it can look."
        }
    end
  end

  # A thread in `koba.json` with the name of the repository or of the project.
  defp thread(config, input) do
    threads = get_in(config, ["discord", "threads"]) || %{}
    short = input["repository"] |> String.split("/") |> List.last()
    wanted = Enum.map([input["name"], short], &String.downcase/1)

    with name when name != nil <- Enum.find(Map.keys(threads), &(String.downcase(&1) in wanted)),
         do: %{"name" => name}
  end

  defp entry(input, config) do
    old = Config.find(config, input["repository"]) || %{}
    # An item that the owner turned off is "not wanted", and the list of the page says so.
    off = for kind <- input["off"], id = item(kind), do: id
    not_wanted = Enum.uniq((old["not_wanted"] || []) ++ off)

    %{"repository" => input["repository"]}
    |> Map.merge(Map.take(old, ~w(path linear_projects github_issues)))
    |> Map.merge(
      if("github_issue" in input["off"] and old == %{},
        do: %{"github_issues" => false},
        else: %{}
      )
    )
    |> Map.merge(if(not_wanted == [], do: %{}, else: %{"not_wanted" => not_wanted}))
  end

  # The item of the setup list that a kind fills.
  defp item("linear"), do: "linear"
  defp item("discord"), do: "discord"
  defp item(_kind), do: nil

  defp team(input, config),
    do: Enum.find([input["team"] | config["linear"]["teams"]], &(&1 not in [nil, ""]))

  defp description(input), do: String.slice(input["purpose"], 0, 255)
  defp issue_title(input), do: "Set up #{input["name"]}"

  defp issue_body(input) do
    purpose = if input["purpose"] == "", do: "", else: "## Purpose\n\n#{input["purpose"]}\n\n"

    purpose <>
      "## Criteria\n\n- [ ] The project has its trackers, its documentation, and its runners."
  end

  defp thread_title(input), do: "Make the Discord thread of #{input["name"]}"

  # The first message of a thread in a forum.
  defp thread_message(input) do
    purpose = if input["purpose"] == "", do: "", else: "\n\n" <> input["purpose"]
    String.slice("The news of the project #{input["name"]}." <> purpose, 0, 1_900)
  end

  defp thread_spec(input, config) do
    guild = get_in(config, ["discord", "guild"])

    """
    ## Goal

    The project #{input["name"]} has a thread in Discord for its news. Koba cannot make a thread, so a person
    makes it#{if guild, do: " in the server #{guild}"}.

    ## Criteria

    - A thread with the name `#{input["name"]}` is there. First look for a thread with this name, also in the
      archived threads. Use it when it is there.
    - The owner writes the number of the thread on the page Projects of Koba. Then `discord.threads` in
      `koba.json` has it, and the list shows "yes".
    """
  end

  @doc "The fixed key of an action."
  def key(kind, repository, name) do
    text = Enum.map_join([kind, repository, name], "\n", &String.downcase/1)
    :sha256 |> :crypto.hash(text) |> Base.encode16(case: :lower) |> binary_part(0, 32)
  end

  ## The actions

  @doc """
  Does one step of a plan. Gives `{:ok, action}`, or `{:error, reason}` when nothing new is there, or
  `{:unsure, reason}` when Koba does not know. `connect` is the existing project of the preview, when the
  owner wants it in place of a new one.
  """
  def run(input, kind, connect \\ nil) when kind in @kinds do
    key = key(kind, input["repository"], input["name"])

    with false <- ServerMode.on?(),
         {:ok, action} <- claim(key, kind, input) do
      result =
        try do
          perform(kind, input, connect)
        rescue
          # The request can be out already.
          error ->
            {:unsure,
             "Koba had an error: #{Exception.message(error) |> String.slice(0, 200)}. Look if it is there."}
        end

      finish(action, result)
    else
      true -> {:error, @refusal}
      error -> error
    end
  end

  # Only one caller gets the action. An action that is done stays done.
  defp claim(key, kind, input) do
    now = now()

    new = %__MODULE__{
      key: key,
      kind: kind,
      repository: input["repository"],
      name: input["name"],
      state: "writes",
      input: input,
      started_at: now
    }

    case Repo.insert(new, on_conflict: :nothing, conflict_target: :key) do
      {:ok, %{id: id} = action} when id != nil ->
        {:ok, action}

      _ ->
        again = from(a in __MODULE__, where: a.key == ^key and a.state == "failed")

        case Repo.update_all(again,
               set: [state: "writes", error: nil, input: input, started_at: now]
             ) do
          {1, _} -> {:ok, Repo.get_by!(__MODULE__, key: key)}
          _ -> {:error, refused(Repo.get_by(__MODULE__, key: key))}
        end
    end
  end

  defp refused(%{state: "done"}), do: "This is done already. Koba makes no second one."
  defp refused(%{state: "writes"}), do: "Koba works on this now."

  defp refused(%{state: "unsure"}),
    do: "Koba does not know if the first try made it. Look, and then say what is there."

  defp refused(_action), do: "Koba cannot start this action"

  defp finish(action, result) do
    changes =
      case result do
        {:ok, data} -> [state: "done", result: data, error: data["note"]]
        {:unsure, reason} -> [state: "unsure", error: reason]
        {:error, reason} -> [state: "failed", error: text(reason)]
      end

    action = action |> Ecto.Changeset.change([finished_at: now()] ++ changes) |> Repo.update!()

    case result do
      {:ok, _} -> {:ok, action}
      {kind, reason} -> {kind, text(reason)}
    end
  end

  defp text(reason) when is_binary(reason), do: reason
  defp text(reason), do: inspect(reason)

  @doc """
  The owner looked after an unsure result. With `result`, the thing is there, and the action is done with it.
  Without one, it is not there, and the action can start again.
  """
  def settle(key, result \\ nil) do
    case Repo.get_by(__MODULE__, key: key) do
      %{state: "unsure"} = action ->
        changes =
          if result,
            do: [state: "done", result: result, error: nil],
            else: [state: "failed", error: "The owner looked: it is not there."]

        {:ok, action |> Ecto.Changeset.change(changes) |> Repo.update!()}

      _ ->
        {:error, "This action is not unsure"}
    end
  end

  defp perform("config", input, _connect) do
    change = fn config ->
      ConfigFile.entry(config, input["repository"], &Map.merge(&1, entry(input, config)))
    end

    with :ok <- ConfigFile.update(change), do: {:ok, %{"file" => Workspace.config_path()}}
  end

  defp perform("linear", input, %{"id" => id, "name" => name}) when is_binary(id),
    do: save_project(input, %{"id" => id, "name" => name, "connected" => true})

  defp perform("linear", input, _connect) do
    config = Workspace.config()

    teams = "query($key: String!) { teams(filter: {key: {eq: $key}}) { nodes { id key } } }"

    create = """
    mutation($input: ProjectCreateInput!) { projectCreate(input: $input) {
      success project { id name url } } }
    """

    with "" <> key <- team(input, config) || {:error, "koba.json has no team of Linear"},
         {:ok, %{"teams" => %{"nodes" => [team | _]}}} <- linear(teams, %{key: key}),
         project = %{name: input["name"], description: description(input), teamIds: [team["id"]]},
         {:ok, %{"projectCreate" => %{"project" => %{"id" => _} = made}}} <-
           linear(create, %{input: project}, :write) do
      save_project(input, Map.take(made, ~w(id name url)))
    else
      {:ok, %{"teams" => _}} ->
        {:error, "Linear has no team with this key"}

      {:ok, _} ->
        {:unsure,
         "Linear gave an answer that Koba does not know. Look in Linear before you try again."}

      {:lost, reason} ->
        {:error, "Linear did not answer (#{reason})"}

      error ->
        error
    end
  end

  defp perform("github_issue", input, _connect) do
    case Tracker.create(
           "github",
           input["repository"],
           issue_title(input),
           issue_body(input),
           "backlog"
         ) do
      {:ok, ticket} ->
        {:ok, %{"number" => ticket.number, "url" => ticket.url, "note" => ticket.note}}

      other ->
        other
    end
  end

  defp perform("discord", input, %{"id" => id, "name" => name}) when is_binary(id),
    do: save_thread(input, %{"id" => id, "name" => name, "connected" => true})

  # Koba looks again, because the preview can be old.
  defp perform("discord", input, _connect) do
    config = Workspace.config()

    case thread(config, input) || Threads.look(config, input["name"]) do
      %{} ->
        {:error, "koba.json has the thread of this project already. Koba makes no second one."}

      {:ok, %{existing: %{"name" => name}}} ->
        {:error, "The thread #{name} is there already. Connect it, and Koba makes no new one."}

      {:ok, place} ->
        case Threads.create(place, input["name"], thread_message(input)) do
          {:ok, made} -> save_thread(input, made)
          {:person, _reason} -> person_thread(input)
          other -> other
        end

      {:person, _reason} ->
        person_thread(input)

      {:error, reason} ->
        {:error, "Koba cannot look for a thread with this name: #{reason}"}
    end
  end

  defp person_thread(input) do
    plan =
      Drafts.add(
        input["repository"],
        "The setup of the project #{input["name"]} needs a person.",
        thread_title(input),
        thread_spec(input, Workspace.config())
      )

    {:ok, %{"plan" => plan.id, "path" => "/plan?repos=#{input["repository"]}"}}
  end

  # The project exists now. A file that Koba cannot write does not make a second project at the next try.
  defp save_project(input, project) do
    add = fn entry ->
      projects = entry["linear_projects"] || []

      if Enum.any?(projects, &(&1["id"] == project["id"])),
        do: entry,
        else: Map.put(entry, "linear_projects", projects ++ [Map.take(project, ~w(id name))])
    end

    case ConfigFile.update(&ConfigFile.entry(&1, input["repository"], add)) do
      :ok ->
        {:ok, project}

      {:error, reason} ->
        {:ok,
         Map.put(
           project,
           "note",
           "The project is there, but koba.json does not have it: #{reason}"
         )}
    end
  end

  # The thread exists now. A file that Koba cannot write does not make a second thread at the next try.
  defp save_thread(input, thread) do
    config = Workspace.config()
    name = input["name"]

    add = fn
      %{"discord" => %{} = discord} = config ->
        threads = Map.put(discord["threads"] || %{}, name, thread["id"])
        %{config | "discord" => Map.put(discord, "threads", threads)}

      _ ->
        {:error, ~s(koba.json has no "discord")}
    end

    result = Map.put(thread, "url", Publisher.link(config, thread["id"]))

    case ConfigFile.update(add) do
      :ok ->
        {:ok, result}

      {:error, reason} ->
        {:ok,
         Map.put(result, "note", "The thread is there, but koba.json does not have it: #{reason}")}
    end
  end

  @doc """
  The owner connects a thread that is there: `discord.threads` gets the name of the project and the number
  of the thread. Gives `:ok` or `{:error, reason}`.
  """
  def connect_thread(name, thread) do
    name = String.trim(name || "")
    thread = String.trim(thread || "")

    cond do
      ServerMode.on?() ->
        {:error, @refusal}

      name == "" ->
        {:error, "The thread needs the name of the project"}

      not (thread =~ ~r/\A\d{5,25}\z/) ->
        {:error, "Write the number of the thread, as Discord shows it"}

      true ->
        ConfigFile.update(fn
          %{"discord" => %{} = discord} = config ->
            threads = Map.put(discord["threads"] || %{}, name, thread)
            %{config | "discord" => Map.put(discord, "threads", threads)}

          _ ->
            {:error, ~s(koba.json has no "discord" with "url" and "guild" yet. Add them first.)}
        end)
    end
  end

  # A write has no second try. Without an answer, the project can exist.
  defp linear(query, variables, kind \\ :read) do
    case Linear.Client.key(Workspace.config()["linear"]["workspace"]) do
      nil ->
        {:error, "Koba has no key for Linear"}

      key ->
        [
          url: Koba.Outside.url(:linear),
          headers: [authorization: key],
          user_agent: "koba",
          receive_timeout: 30_000,
          retry: false
        ]
        |> Keyword.merge(Application.get_env(:koba, :tracker_options, []))
        |> Koba.Outside.new()
        |> Req.post(json: %{query: query, variables: variables})
        |> case do
          {:ok, %{body: %{"errors" => [%{"message" => message} | _]}}} ->
            {:error, message}

          {:ok, %{status: 200, body: %{"data" => data}}} ->
            {:ok, data}

          {:ok, %{status: status}} when status < 500 ->
            {:error, "Linear refused the request (HTTP #{status})"}

          {:ok, %{status: status}} ->
            lost(kind, "HTTP #{status}")

          {:error, error} ->
            lost(kind, Exception.message(error))
        end
    end
  end

  defp lost(:read, reason), do: {:lost, reason}

  defp lost(:write, reason),
    do: {:unsure, "The answer did not arrive (#{reason}). Look in Linear before you try again."}

  defp now, do: DateTime.utc_now(:second)
end
