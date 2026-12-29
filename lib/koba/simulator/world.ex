defmodule Koba.Simulator.World do
  @moduledoc """
  The state of the simulated outside world, in the memory of this Koba. It starts from
  `priv/simulator/seed.json`. A new start of Koba, or the button on the page Simulator, gives the seed again.

  The maps have text keys. Each write of Koba is in `"writes"`, and each request that the simulator does not
  know is in `"unknown"`, the newest first.
  """
  use Agent

  require Logger

  @kept 300

  def start_link(_options), do: Agent.start_link(&load/0, name: __MODULE__)

  def get(read), do: Agent.get(__MODULE__, read)
  def update(change), do: Agent.update(__MODULE__, change)
  def get_and_update(change), do: Agent.get_and_update(__MODULE__, change)

  @doc "Gives the seed again, and forgets each write."
  def reset do
    Agent.update(__MODULE__, fn _ -> load() end)
    tell()
  end

  @doc "The file of the seed. `KOBA_SIMULATOR_SEED` names another one."
  def seed_file,
    do:
      System.get_env("KOBA_SIMULATOR_SEED") ||
        Application.app_dir(:koba, "priv/simulator/seed.json")

  @doc "The seed as it is in the file."
  def seed, do: seed_file() |> File.read!() |> Jason.decode!()

  @doc "Writes down what Koba changed. `detail` is a map or a text."
  def record(state, service, action, target, detail \\ %{}) do
    write = %{
      "at" => now(),
      "service" => service,
      "action" => action,
      "target" => to_string(target),
      "detail" => detail
    }

    Map.update!(state, "writes", &Enum.take([write | &1], @kept))
  end

  @doc "Writes down a request that the simulator cannot answer, so that a gap is easy to see."
  def unknown(service, text) do
    text = text |> to_string() |> String.slice(0, 4_000)
    Logger.warning("The simulator of #{service} does not know this request: #{text}")

    update(fn state ->
      entry = %{"at" => now(), "service" => service, "text" => text}
      Map.update!(state, "unknown", &Enum.take([entry | &1], @kept))
    end)

    tell()
  end

  @doc "The pages that show the simulator read it again."
  def tell, do: Phoenix.PubSub.broadcast(Koba.PubSub, "simulator", :simulator_changed)

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, "simulator")

  def now, do: DateTime.utc_now(:second) |> DateTime.to_iso8601()

  @doc "A time some days before now, or after it for a negative number."
  def ago(days) when is_number(days),
    do: DateTime.utc_now(:second) |> DateTime.add(round(-days * 86_400)) |> DateTime.to_iso8601()

  def ago(_), do: now()

  ## The seed

  defp load do
    seed = seed()
    boards = Enum.map(seed["github"]["boards"] || [], &board/1)

    %{
      "viewer" => seed["viewer"],
      "users" => Map.new(seed["users"] || [], &{&1["login"], &1["kind"] || "User"}),
      "trusted" => seed["trusted"] || %{},
      "github" => %{
        "boards" => boards,
        "repositories" =>
          Map.new(seed["github"]["repositories"], fn repository ->
            {String.downcase(repository["name"]), repository(repository, boards)}
          end)
      },
      "linear" => linear(seed["linear"] || %{}),
      "discord" => seed["discord"] || %{"guild" => "0", "threads" => %{}},
      "messages" => [],
      "osv" => seed["osv"] || %{"advisories" => []},
      "writes" => [],
      "unknown" => [],
      "next" => 1_000
    }
  end

  defp board(board) do
    id = "PVT_#{board["owner"]}_#{board["number"]}"

    %{
      "id" => id,
      "owner" => board["owner"],
      "number" => board["number"],
      "title" => board["title"],
      "closed" => board["closed"] == true,
      "field" => "PVTSSF_#{board["number"]}",
      "statuses" => for(name <- board["statuses"], do: %{"id" => option(name), "name" => name}),
      "repositories" => Enum.map(board["repositories"] || [], &String.downcase/1)
    }
  end

  @doc "The id of a status of a board."
  def option(name), do: "OPT_" <> String.replace(name, ~r/\W+/, "_")

  defp repository(repository, boards) do
    name = repository["name"]
    slug = slug(name)
    board = Enum.find(boards, &(String.downcase(name) in &1["repositories"]))

    %{
      "id" => "R_#{slug}",
      "name" => name,
      "description" => repository["description"],
      "default_branch" => repository["default_branch"] || "main",
      "private" => repository["private"] == true,
      "archived" => repository["archived"] == true,
      "pushed_at" => ago(repository["pushed_days_ago"] || 1),
      "labels" => for(label <- repository["labels"] || [], do: label(slug, label)),
      "milestones" =>
        for milestone <- repository["milestones"] || [] do
          %{
            "id" => "MI_#{slug}_#{slug(milestone["title"])}",
            "title" => milestone["title"],
            "state" => milestone["state"] || "OPEN",
            "due_on" => milestone["due_in_days"] && ago(-milestone["due_in_days"])
          }
        end,
      "tags" => repository["tags"] || [],
      "releases" =>
        for release <- repository["releases"] || [] do
          %{
            "tag" => release["tag"],
            "name" => release["name"] || release["tag"],
            "body" => release["body"] || "",
            "draft" => release["draft"] == true,
            "at" => ago(release["days_ago"] || 1)
          }
        end,
      "issues" => Enum.map(repository["issues"] || [], &issue(&1, name, board)),
      "pulls" => Enum.map(repository["pulls"] || [], &pull(&1, name)),
      "check_runs" => repository["check_runs"] || [],
      "workflow_runs" =>
        for {run, index} <- Enum.with_index(repository["workflow_runs"] || [], 1) do
          run
          |> Map.put("id", index)
          |> Map.put("at", ago(run["days_ago"] || 1))
          |> Map.put_new("status", "completed")
        end,
      "files" => repository["files"] || %{}
    }
  end

  def label(slug, name), do: %{"id" => "LA_#{slug}_#{slug(name)}", "name" => name}

  def slug(text), do: text |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "_")

  defp issue(issue, repository, board) do
    slug = slug(repository)
    created = ago(issue["days_ago"] || 1)
    closed? = issue["state"] == "CLOSED"

    %{
      "id" => "I_#{slug}_#{issue["number"]}",
      "kind" => "Issue",
      "number" => issue["number"],
      "title" => issue["title"],
      "body" => issue["body"] || "",
      "author" => issue["author"],
      "state" => if(closed?, do: "CLOSED", else: "OPEN"),
      "closed_at" => if(closed?, do: ago(issue["closed_days_ago"] || 0)),
      "created_at" => created,
      "updated_at" => created,
      "labels" => issue["labels"] || [],
      "assignees" => issue["assignees"] || [],
      "milestone" => issue["milestone"],
      "type" => issue["type"],
      "scenario" => issue["scenario"] || "happy",
      "board" =>
        if board && issue["status"] do
          %{
            "project" => board["id"],
            "item" => "PVTI_#{slug}_#{issue["number"]}",
            "status" => issue["status"],
            "status_at" => created,
            "priority" => issue["priority"]
          }
        end,
      "comments" =>
        for {comment, index} <- Enum.with_index(issue["comments"] || [], 1) do
          %{
            "id" => "IC_#{slug}_#{issue["number"]}_#{index}",
            "author" => comment["author"],
            "body" => comment["body"],
            "created_at" => ago(comment["days_ago"] || 0)
          }
        end
    }
  end

  defp pull(pull, repository) do
    slug = slug(repository)
    at = ago(pull["days_ago"] || 1)
    head = :crypto.hash(:sha, "#{repository}##{pull["number"]}") |> Base.encode16(case: :lower)

    %{
      "id" => "PR_#{slug}_#{pull["number"]}",
      "kind" => "PullRequest",
      "number" => pull["number"],
      "title" => pull["title"],
      "body" => pull["body"] || "",
      "author" => pull["author"],
      "state" => pull["state"] || "OPEN",
      "draft" => pull["draft"] == true,
      "branch" => pull["branch"],
      "base" => pull["base"] || "main",
      "head" => head,
      "merge_commit" => nil,
      "merged_at" => if(pull["state"] == "MERGED", do: at),
      "created_at" => at,
      "updated_at" => at,
      "labels" => pull["labels"] || [],
      "assignees" => pull["assignees"] || [],
      "milestone" => pull["milestone"],
      "checks" => pull["checks"],
      "review" => pull["review"],
      "conflict" => pull["conflict"] == true,
      "closes" => pull["closes"] || [],
      "board" => nil,
      "comments" => []
    }
  end

  defp linear(linear) do
    teams =
      for team <- linear["teams"] || [] do
        states =
          for {state, index} <- Enum.with_index(team["states"] || []) do
            %{
              "id" => "state-#{String.downcase(team["key"])}-#{slug(state["name"])}",
              "name" => state["name"],
              "type" => state["type"],
              "position" => index
            }
          end

        %{
          "id" => "team-" <> String.downcase(team["key"]),
          "key" => team["key"],
          "name" => team["name"],
          "states" => states
        }
      end

    %{
      "workspace" => linear["workspace"] || "pilot",
      "teams" => teams,
      "projects" =>
        for project <- linear["projects"] || [] do
          %{
            "id" => project["id"],
            "name" => project["name"],
            "description" => project["description"] || "",
            "status" => project["status"] || "started",
            "team" => project["team"]
          }
        end,
      "issues" =>
        for issue <- linear["issues"] || [] do
          created = ago(issue["days_ago"] || 1)
          team = Enum.find(teams, &(&1["key"] == issue["team"]))
          state = Enum.find(team["states"], &(&1["name"] == issue["state"]))

          %{
            "id" => "issue-#{String.downcase(issue["team"])}-#{issue["number"]}",
            "identifier" => "#{issue["team"]}-#{issue["number"]}",
            "number" => issue["number"],
            "team" => issue["team"],
            "project" => issue["project"],
            "title" => issue["title"],
            "body" => issue["body"] || "",
            "state" => state["id"],
            "priority" => issue["priority"] || 0,
            "assignee" => issue["assignee"],
            "creator" => issue["creator"],
            "scenario" => issue["scenario"] || "happy",
            "created_at" => created,
            "updated_at" => created,
            "started_at" => if(state["type"] == "started", do: created),
            "closed_at" =>
              if(state["type"] in ~w(completed canceled),
                do: ago(issue["closed_days_ago"] || 0)
              ),
            "labels" => issue["labels"] || [],
            "attachments" => issue["attachments"] || [],
            "comments" =>
              for comment <- issue["comments"] || [] do
                %{
                  "author" => comment["author"],
                  "body" => comment["body"],
                  "created_at" => ago(comment["days_ago"] || 0)
                }
              end
          }
        end
    }
  end
end
