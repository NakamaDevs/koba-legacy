defmodule Koba.Api.Pages do
  @moduledoc """
  What MCP, the API, and the command `koba page` read of each page of Koba. See
  `docs/specs/k52-read-everything-through-mcp.md`.

  Each entry has the address of its page. `shows` names each card and each component of the page, with the
  part that has the same data, or `"summary"`. A test compares it with the code of the pages, so a new card
  needs a new line here. A `*` is for the part of an ID that comes from the data, and `without` names what the answer does not have, with the reason.

  The function in `read` gets the arguments. It gives `{:ok, summary, parts}` or `{:error, :not_found}`.
  """

  alias Koba.Api.Pages.{Boards, Jobs, Places}
  alias Koba.Api.Pages.Releases
  alias Koba.Api.Size
  alias Koba.Tickets.Finding

  @longest 200
  @number 1..9_000_000_000
  @work_states ~w(done failed running waiting stopped interrupted skipped problem)

  @pages [
    %{
      name: "home",
      address: "/",
      read: {Boards, :home},
      about:
        "What changed since the last visit of the owner on Home, and the work by priority, date, repository " <>
          "and status, with recent results, draft reviews and active questions.",
      parts:
        ~w(changes work recent priorities old_drafts questions waiting projects quiet in_work closed_with_pulls cycles failed_reads stalls),
      fields: ~w(cycle order repository q view),
      shows: %{
        "work-ticket" => "work",
        ".owner_test" => "work",
        "recent-results" => "recent",
        ".decision" => "questions",
        "draft-overview" => "old_drafts",
        ".live_component" => "stalls",
        ".config_notice" => "summary",
        ".no_linear_key" => "summary",
        ".no_answer" => "failed_reads",
        "agent-questions" => "questions",
        ".question_line" => "questions",
        ".cycle_filter" => "cycles",
        "projects" => "projects",
        ".project_lines" => "quiet",
        ".closed_with_pulls" => "closed_with_pulls",
        ".waiting_card" => "waiting",
        "in-work" => "in_work"
      }
    },
    %{
      name: "tickets",
      address: "/tickets",
      read: {Boards, :tickets},
      about:
        "The open tickets of all repositories or of one, the tickets that have no repository, and what closed " <>
          "tickets left on this computer",
      parts:
        ~w(tickets waiting repositories cycles closed_with_pulls failed_reads unplaced unplaced_projects) ++
          ~w(done done_other shared),
      fields: ~w(repository state cycle order),
      states: Enum.map(Finding.states(), &to_string/1),
      shows: %{
        ".cycle_filter" => "cycles",
        ".config_notice" => "summary",
        ".no_linear_key" => "summary",
        ".no_trusted_list" => "summary",
        ".no_answer" => "failed_reads",
        ".closed_with_pulls" => "closed_with_pulls",
        ".waiting_card" => "waiting",
        "tickets" => "tickets",
        ".question_line" => "waiting",
        "unplaced" => "unplaced",
        "done" => "done",
        "shared" => "shared"
      },
      without: %{
        "cleanup-confirm" => "It is the form of a clean-up that the owner started on the page",
        "cleanup-report" => "The result of a clean-up stays in the browser session of the owner"
      }
    },
    %{
      name: "tasks",
      address: "/tasks",
      read: {Jobs, :tasks},
      about:
        "What Koba does at fixed times: the reviews, the boards, and the regular reads with their last run, the " <>
          "warnings, and the queue. The page board has the details of a board",
      parts: ~w(warnings queue lanes reviews programs boards reads),
      fields: [],
      shows: %{
        ".config_notice" => "summary",
        ".task_alerts" => "warnings",
        ".task_queue" => "queue",
        "project-reviews" => "reviews",
        "programs" => "programs",
        "project-boards" => "boards",
        "regular-reads" => "reads"
      }
    },
    %{
      name: "task",
      address: "/tasks/:id",
      read: {Jobs, :task},
      about:
        "One task (id) with one run, which is the newest one without run: its steps, its numbers, its pieces of " <>
          "work, its projects, the times of its checks, its code, and the earlier runs. A piece has its log in " <>
          "the page log, and a project has its report in the page project",
      parts: ~w(pieces projects checks runs warnings queue lanes code),
      fields: ~w(id run repository state check),
      needs: ["id"],
      states: @work_states,
      shows: %{
        ".task_alerts" => "warnings",
        ".task_queue" => "queue",
        "workflow" => "summary",
        "owner-task" => "summary",
        "choice" => "projects",
        "trace" => "pieces",
        "metrics" => "checks",
        "code" => "code",
        "projects" => "projects",
        "runs" => "runs"
      }
    },
    %{
      name: "board",
      address: "/boards/:owner/:name",
      read: {Jobs, :board},
      about:
        "The board of one repository: each change that Koba proposes with its rule and its reason, the rules, the " <>
          "earlier runs, and what the person left out. With run, the changes of this run. Only the person can " <>
          "accept a change, on the page",
      parts: ~w(changes counts missing rules own_rules runs left_out warnings),
      fields: ~w(repository run),
      needs: ["repository"],
      shows: %{
        ".task_alerts" => "warnings",
        ".board_progress" => "summary",
        ".board_rules" => "own_rules",
        ".board_preview" => "changes",
        ".board_run" => "changes",
        ".board_result" => "changes",
        ".board_left_out" => "left_out",
        "history" => "runs"
      }
    },
    %{
      name: "log",
      address: "/tasks/:id",
      read: {Jobs, :log},
      about:
        "The log of one piece of work (item), by lines. Without offset, it has the last lines",
      parts: ["lines"],
      fields: ["item"],
      needs: ["item"],
      shows: %{}
    },
    %{
      name: "project",
      address: "/tasks/:id",
      read: {Jobs, :project},
      about:
        "One project of a run (item): its report by lines, and the code and the output of its checks",
      parts: ~w(report preview checks errors),
      fields: ["item"],
      needs: ["item"],
      shows: %{}
    },
    %{
      name: "runs-review",
      address: "/runs-review",
      read: {Koba.Api.Pages.RunsReview, :read},
      about:
        "What repeats in the runs of the tickets: the same failure, a correction without an effect, and a step " <>
          "that goes back. Each group has its cause, its proof, its ticket, and what Koba did. The summary says " <>
          "what pays for the sessions, and limits has the use of the subscription in percent",
      parts: ~w(groups limits),
      fields: ~w(repository state),
      states: ~w(found ticket owner limit helped came_back all),
      shows: %{
        "payment" => "limits",
        "review-settings" => "summary",
        "check-line" => "summary",
        "groups" => "groups"
      }
    },
    %{
      name: "slow",
      address: "/slow",
      read: {Koba.Api.Pages.Slow, :read},
      about:
        "What makes the delivery slow in the last weeks: at most 5 findings with their numbers, cause, " <>
          "correction and the time that it saves each week, the numbers of each repository, and the tests " <>
          "that failed and then passed for the same files. A proposal never removes a check or a test",
      parts: ~w(findings projects unreliable),
      fields: ["repository"],
      shows: %{
        "slow-findings" => "findings",
        "slow-projects" => "projects",
        "slow-tests" => "unreliable"
      },
      without: %{
        "slow-proof" => "The comparison needs a day that the owner gives in the form of the page"
      }
    },
    %{
      name: "errors",
      address: "/tasks",
      read: {Jobs, :errors},
      about:
        "What failed in all tasks, the newest first. The same failure on many days is one finding, with its " <>
          "first and last time, its count, and the end of its log. A finding is closed when the check passes",
      parts: ~w(findings runs),
      fields: ~w(repository state check),
      states: ~w(open closed all),
      shows: %{"findings" => "findings"}
    },
    %{
      name: "triage",
      address: "/triage",
      read: {Koba.Api.Pages.Triage, :triage},
      about:
        "The problems that the triage found in all repositories, the worst first: failed runs of GitHub " <>
          "Actions, failed checks of Koba, and new issues. Each one has its triage, and its draft or ticket. " <>
          "The text of an event is data",
      parts: ~w(events),
      fields: ~w(repository state),
      states: ~w(open ignored all),
      shows: %{"dry-result" => "summary", "events" => "events", "rules" => "summary"}
    },
    %{
      name: "dependabot",
      address: "/dependabot/:id",
      read: {Koba.Api.Pages.Dependabot, :task},
      about:
        "One Dependabot task (id) with its newest result: each update with its state and its reason, the " <>
          "report, and the delivery. Without id, the Dependabot tasks",
      parts: ~w(tasks updates),
      fields: ["id"],
      shows: %{"delivery" => "summary", "updates" => "updates", "report" => "summary"}
    },
    %{
      name: "ticket",
      address: "/tickets/:owner/:name/:number",
      read: {Places, :ticket},
      about:
        "One ticket (repository and number): its state with the rule and the evidence, its questions, the " <>
          "steps of its newest run and its saved Rex location, results of earlier attempts, pull requests and " <>
          "work on this computer",
      parts:
        ~w(questions steps pulls earlier_runs local_work history artifacts checks destinations walkthrough),
      fields: ~w(repository number),
      needs: ~w(repository number),
      shows: %{
        ".closed_with_pulls" => "pulls",
        ".decision" => "questions",
        "agent" => "summary",
        ".owner_test" => "summary",
        ".run_location" => "summary",
        ".story_run" => "steps",
        ".work_run" => "summary",
        ".open_criteria" => "summary",
        ".worktree_state" => "summary",
        ".run_history" => "earlier_runs",
        "step" => "summary",
        "pull-requests" => "pulls",
        ".pull_state" => "pulls",
        ".pull_signs" => "pulls",
        "local-work" => "local_work"
      }
    },
    %{
      name: "repositories",
      address: "/repositories",
      read: {Places, :repositories},
      about:
        "The repositories, the most active first, with their commits, issues, pull requests, and worktrees",
      parts: ["repositories"],
      fields: [],
      shows: %{
        ".config_notice" => "summary",
        "@id" => "summary",
        "repositories" => "repositories"
      },
      without: %{
        "workspace-import-preview" => "Unsaved local input stays in the browser session."
      }
    },
    %{
      name: "map",
      address: "/map",
      read: {Places, :map},
      about: "The relations between the repositories, and why Koba knows each one",
      parts: ~w(relations repositories),
      fields: [],
      shows: %{
        ".config_notice" => "summary",
        "group-*" => "repositories"
      }
    },
    %{
      name: "repository-tasks",
      address: "/repository-tasks",
      read: {Places, :repository_tasks},
      about:
        "The tasks that the repositories have in their files, such as verify, with their code. text finds words",
      parts: ~w(repositories tasks),
      fields: ~w(repository text),
      shows: %{"repository-*" => "repositories"}
    },
    %{
      name: "plan",
      address: "/plan",
      read: {Places, :plan},
      about:
        "The last plans, and the tickets that each one proposes with their specs, before the person adds them",
      parts: ~w(plans items repositories),
      fields: ["repository"],
      shows: %{".config_notice" => "summary", ".planner" => "plans"}
    },
    %{
      name: "agents",
      address: "/agents",
      read: {Places, :agents},
      about:
        "The last agents with their state and their message, the queue of tickets in its order and why each " <>
          "one waits, the heavy steps that work or wait, and the settings of the places",
      parts: ~w(agents queue heavy_steps paused),
      fields: [],
      shows: %{
        "agents" => "agents",
        ".question_line" => "agents",
        ".queue" => "queue",
        "pause-all" => "paused",
        ".queue_limit" => "summary",
        "heavy" => "heavy_steps",
        "places" => "summary"
      }
    },
    %{
      name: "releases",
      address: "/releases",
      read: {Releases, :releases},
      about:
        "The release tasks of the queue with their parts, the releases of each repository with their tickets, " <>
          "pull requests and changes without a ticket, the work that waits for a release, and for each week the " <>
          "time that tickets waited for a person, the faults after a release, and the reverts",
      parts: ~w(tasks releases demo_videos waits weeks faults),
      fields: ["repository"],
      shows: %{
        ".release_tasks" => "tasks",
        ".demo_videos" => "demo_videos",
        ".timeline" => "releases",
        ".release" => "waits",
        ".quality" => "weeks"
      }
    },
    %{
      name: "steps",
      address: "/steps",
      read: {Places, :steps},
      about:
        "The instructions of the 20 steps. With repository, also the files of this repository, and its rules " <>
          "for a spec and a plan",
      parts: ~w(steps rules),
      fields: ["repository"],
      shows: %{
        "planner-rules" => "rules",
        "step-instructions" => "steps",
        "repository-steps" => "steps"
      }
    },
    %{
      name: "notifications",
      address: "/notifications",
      read: {Places, :notifications},
      about:
        "The notifications that Koba keeps until the person acts, the newest first, with their delivery to " <>
          "Discord. state is open (the default) or done",
      parts: ~w(notifications discord),
      fields: ["state"],
      states: ~w(open done),
      shows: %{
        "notices" => "notifications",
        ".notice_row" => "notifications",
        "discord" => "discord"
      }
    },
    %{
      name: "models",
      address: "/models",
      read: {Places, :models},
      about:
        "The model of Claude for each step, and what each step and model used: tries, failures, time, and " <>
          "the use of the sessions. A subscription has tokens, and only an API key has dollars",
      parts: ~w(subscriptions models costs),
      fields: [],
      shows: %{
        ".subscriptions" => "subscriptions",
        "models" => "models",
        "models-report" => "costs"
      },
      without: %{
        ".profiles" => "Only the local settings page can read agent profiles and grants."
      }
    },
    %{
      name: "jido",
      address: "/jido",
      read: {Places, :jido},
      about:
        "Why a save of a ticket failed, the newest first, and the numbers and the times in milliseconds of the " <>
          "turns and the saves of the Jido agents, since the start of Koba",
      parts: ["failures"],
      fields: [],
      shows: %{"@id" => "summary", "jido-failures" => "failures"}
    },
    %{
      name: "computers",
      address: "/computers",
      read: {Places, :computers},
      about:
        "The computers, their connections and the clones in each named root, the environments of this " <>
          "computer (worktrees with their own services, and virtual machines), and what belongs to no environment",
      parts: ["computers", "targets", "environments", "leftovers"],
      fields: [],
      shows: %{
        "computer-*" => "computers",
        "environments" => "environments",
        "leftovers" => "leftovers",
        "machines-settings" => "summary",
        "target-inventory" => "targets",
        ".computer_connection" => "computers",
        ".computer_rex" => "computers"
      },
      without: %{"this-computer" => "It has only links to other pages"}
    },
    %{
      name: "computer",
      address: "/computers/:id",
      read: {Places, :computer},
      about: "One of these computers (id), with its clones and their worktrees",
      parts: ["clones"],
      fields: ["id"],
      needs: ["id"],
      shows: %{
        "clones" => "clones",
        "recovery" => "summary",
        ".computer_connection" => "summary",
        ".computer_rex" => "summary"
      }
    },
    %{
      name: "sessions",
      address: "/sessions",
      read: {Places, :sessions},
      about: "The agent sessions of all repositories, the newest first, with their numbers",
      parts: ~w(sessions repositories),
      fields: ["repository"],
      shows: %{"notices" => "repositories"}
    },
    %{
      name: "session",
      address: "/sessions/:id",
      read: {Places, :session},
      about: "The numbers and the checkpoints of one session (id), without its text",
      parts: ["checkpoints"],
      fields: ["id"],
      needs: ["id"],
      shows: %{".ticket_links" => "checkpoints"},
      without: %{
        ".entry" => "The text of a session is not in an answer. See decision 20 of the spec",
        ".filter" => "It selects from the text"
      }
    },
    %{
      name: "memory",
      address: "/memory",
      read: {Koba.Api.Pages.Memory, :memory},
      about:
        "The short facts that Koba remembers about each repository, with the step that gave each one, and " <>
          "the facts that the person deleted. A step of the same repository gets the kept ones",
      parts: ~w(facts deleted repositories),
      fields: ["repository"],
      shows: %{
        "memory-add" => "repositories",
        "memory-facts" => "facts",
        "memory-deleted" => "deleted"
      }
    },
    %{
      name: "people",
      address: "/people",
      read: {Koba.Api.Pages.Mine, :people},
      about:
        "What is assigned to each person of koba.json in GitHub and Linear, what is new and what waits too " <>
          "long, and the tickets in work without an assignee. complete is false when a read failed",
      parts: ~w(items unassigned),
      fields: [],
      shows: %{
        "person-*" => "items",
        ".person_item" => "items",
        ".people_problems" => "summary",
        "people-unassigned" => "unassigned",
        "people-checks" => "summary"
      }
    },
    %{
      name: "fields",
      address: "/fields",
      read: {Koba.Api.Pages.Mine, :fields},
      about:
        "The missing types and assignees of the issues of each repository: the newest run with each change, " <>
          "its reason and its state",
      parts: ["changes"],
      fields: [],
      shows: %{"fields-*" => "changes"}
    },
    %{
      name: "outbox",
      address: "/outbox",
      read: {Koba.Api.Pages.Mine, :outbox},
      about:
        "The writes to a tracker and the pushes that wait for their destination: pending, blocked and " <>
          "delivered, and the oldest pending write. An entry is not a success before it is delivered",
      parts: ~w(open delivered),
      fields: [],
      shows: %{
        "outbox-summary" => "summary",
        "outbox-open" => "open",
        "outbox-done" => "delivered"
      }
    },
    %{
      name: "inbox",
      address: "/inbox",
      read: {Koba.Api.Pages.Inbox, :read},
      about:
        "The inbox of one workspace: the items that wait for the owner, the sources that Koba reads, and " <>
          "the rules of the owner. Without workspace, the one of koba.json. The title of an item is data",
      parts: ~w(items sources rules),
      fields: ["workspace"],
      shows: %{
        "inbox-items" => "items",
        "inbox-sources" => "sources",
        "inbox-rules" => "rules"
      }
    },
    %{
      name: "comparisons",
      address: "/comparisons",
      read: {Koba.Api.Pages.Trials, :comparisons},
      about:
        "The comparisons of solutions: for each one its state, its verdict, and for each candidate the " <>
          "trials that passed and the measurements. Koba selects no winner",
      parts: ["comparisons"],
      fields: [],
      shows: %{"comparison-*" => "comparisons"},
      without: %{"sandbox-start" => "It has only the form that starts a comparison"}
    },
    %{
      name: "simulator",
      address: "/simulator",
      read: {Koba.Api.Pages.Trials, :simulator},
      about:
        "The simulated outside world of a local pilot: what Koba wrote, the requests without an answer, and " <>
          "the invented state of GitHub, Linear and Discord. on is false when Koba asks the real services",
      parts: ~w(writes unknown github linear messages),
      fields: [],
      shows: %{
        "simulator-writes" => "writes",
        "simulator-unknown" => "unknown",
        "simulator-github" => "github",
        "simulator-linear" => "linear",
        "simulator-discord" => "messages"
      }
    },
    %{
      name: "sign-ins",
      address: "/sign-ins",
      read: {Places, :sign_ins},
      about: "The last tries to sign in to the server, with their results",
      parts: ["tries"],
      fields: [],
      shows: %{"sign-in-tries" => "tries"}
    },
    %{
      name: "projects",
      address: "/projects",
      read: {Koba.Api.Pages.Projects, :projects},
      about:
        "What each project has and what is missing: yes, no, not_wanted, or unknown for each item, with its " <>
          "source and the time of the check. With missing, only the projects with a gap. Also the telemetry " <>
          "of each part of each project",
      parts: ~w(projects telemetry),
      fields: ["missing"],
      shows: %{
        ".config_notice" => "summary",
        "project-setup-list" => "projects",
        "project-telemetry" => "telemetry"
      },
      without: %{"project-setup" => "Only the owner sets up a project, on the page"}
    },
    %{
      name: "dependencies",
      address: "/dependencies",
      read: {Koba.Api.Pages.Projects, :dependencies},
      about:
        "What each repository needs and what needs it, found in the files or named by a person, with the " <>
          "lines that are broken or old. With repository, only this one",
      parts: ~w(lines problems packages),
      fields: ["repository"],
      shows: %{"dependencies-*" => "lines"}
    },
    %{
      name: "security",
      address: "/security",
      read: {Koba.Api.Pages.Projects, :security},
      about:
        "The known vulnerabilities of the packages of each repository, the last read of each source, and the " <>
          "lock files that no source checked. With repository, only this one",
      parts: ~w(findings reads not_checked),
      fields: ["repository"],
      shows: %{"security-*" => "findings"}
    },
    %{
      name: "day",
      address: "/day",
      read: {Koba.Api.Pages.Projects, :day},
      about:
        "The page of the day: what shipped in the last 24 hours, its demos, what was not proven, at most " <>
          "three decisions with the recommendation, and the text of the message of the day",
      parts: ~w(decisions shipped demos not_proven),
      fields: [],
      shows: %{
        "day-decisions" => "decisions",
        "day-shipped" => "shipped",
        "day-demos" => "demos",
        "day-not-proven" => "not_proven",
        "day-message" => "summary"
      }
    },
    %{
      name: "settings",
      address: "/settings",
      read: {Koba.Api.Pages.Projects, :settings},
      about:
        "The computers, the groups of repositories, where the scheduled tasks run, and the number of rows " <>
          "of the history. No key is in the answer",
      parts: ~w(computers groups history),
      fields: [],
      shows: %{
        "settings-computers" => "computers",
        ".computer_connection" => "computers",
        ".computer_rex" => "computers",
        "settings-groups" => "groups",
        "settings-schedule" => "summary",
        "settings-history" => "history"
      },
      without: %{
        "settings-projects" => "It has only links to other pages",
        "settings-agents" => "The pages agents and models have it",
        "settings-access" => "It has only links and the button to sign out"
      }
    }
  ]

  def all, do: @pages
  def names, do: Enum.map(@pages, & &1.name)

  @doc "Checks the arguments. The text of an error never has a value of the request."
  def check(fields) when fields == %{}, do: {:ok, fields}

  # The answers have a number of GitHub as a number.
  def check(%{"number" => number} = fields) when is_integer(number),
    do: check(%{fields | "number" => to_string(number)})

  def check(%{"name" => name} = fields) do
    case Enum.find(@pages, &(&1.name == name)) do
      nil ->
        {:error, "The field name must be one of #{Enum.join(names(), ", ")}."}

      page ->
        known = arguments(page)
        missing = (page[:needs] || []) -- Map.keys(fields)

        cond do
          Map.keys(fields) -- ["name" | known] != [] ->
            {:error,
             "The page #{name} does not know one of the fields. It knows #{Enum.join(known, ", ")}."}

          missing != [] ->
            {:error, "The page #{name} needs #{Enum.join(missing, " and ")}."}

          wrong = Enum.find(known, &(is_map_key(fields, &1) and not good?(&1, fields[&1], page))) ->
            {:error, "Koba cannot use the value of #{wrong}. It must be #{help(wrong, page)}."}

          fields["offset"] != nil and fields["part"] == nil and length(page.parts) > 1 ->
            {:error, "The field offset needs the field part."}

          true ->
            {:ok, fields}
        end
    end
  end

  def check(_fields), do: {:error, "The field name must say which page to read."}

  @doc "The answer for these arguments, which have texts as keys."
  def read(fields) do
    with {:ok, fields} <- check(fields) do
      case Enum.find(@pages, &(&1.name == fields["name"])) do
        nil -> {:ok, Size.answer(head("pages", %{}), [{"pages", list()}], %{})}
        page -> read(page, fields)
      end
    else
      {:error, text} -> {:error, "wrong_arguments", text}
    end
  end

  defp read(page, fields) do
    {module, function} = page.read

    case apply(module, function, [fields]) do
      {:ok, summary, parts} ->
        only = fields["part"]
        parts = if only, do: Enum.filter(parts, &(elem(&1, 0) == only)), else: parts
        {:ok, Size.answer(head(page.name, if(only, do: %{}, else: summary)), parts, fields)}

      {:error, :not_found} ->
        {:error, "not_found", "Koba does not know this ID."}
    end
  end

  defp head(name, summary),
    do: %{page: name, now: DateTime.utc_now(:second), summary: summary}

  defp list do
    Size.part(@pages, fn page ->
      %{
        name: page.name,
        about: page.about,
        parts: page.parts,
        arguments: arguments(page),
        needs: page[:needs] || [],
        states: page[:states] || []
      }
    end)
  end

  defp arguments(page), do: ["part", "offset" | page.fields]

  defp good?("part", value, page), do: value in page.parts
  defp good?("state", value, page), do: value in page.states
  defp good?("cycle", value, _page), do: value in ~w(current all)
  defp good?("view", value, _page), do: Koba.Delivery.view?(value)
  defp good?("order", value, _page), do: value in ~w(priority date)
  defp good?("offset", value, _page), do: is_integer(value) and value in 0..10_000_000

  defp good?(name, value, _page) when name in ~w(run item),
    do: is_integer(value) and value in @number

  defp good?(_name, value, _page),
    do:
      is_binary(value) and String.printable?(value) and String.trim(value) != "" and
        String.length(value) <= @longest

  defp help("part", page), do: "one of #{Enum.join(page.parts, ", ")}"
  defp help("state", page), do: "one of #{Enum.join(page.states, ", ")}"
  defp help("cycle", _page), do: "current or all"
  defp help("view", _page), do: "one of " <> Enum.join(Koba.Delivery.views(), ", ")
  defp help("order", _page), do: "priority or date"
  defp help("offset", _page), do: "a number that is not negative"
  defp help(name, _page) when name in ~w(run item), do: "the number of an ID"
  defp help(_name, _page), do: "a text with at most #{@longest} characters"
end
