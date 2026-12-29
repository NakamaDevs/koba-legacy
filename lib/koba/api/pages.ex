defmodule Koba.Api.Pages do
  @moduledoc """
  What MCP, the API, and the command `koba page` read of each page of Koba. See
  `docs/specs/k52-read-everything-through-mcp.md`.

  Each entry has the address of its page. `shows` names each card and each component of the page, with the
  part that has the same data, or `"summary"`. A test compares it with the code of the pages, so a new card
  needs a new line here.

  The function in `read` gets the arguments. It gives `{:ok, summary, parts}` or `{:error, :not_found}`.
  """

  alias Koba.Api.Pages.{Boards, Jobs}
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
        "What is pressing in all repositories: the questions of the agents, the tickets that wait for the " <>
          "person, the projects with their cycles, and the work on this computer",
      parts: ~w(questions waiting projects quiet in_work closed_with_pulls cycles),
      fields: ~w(cycle order),
      shows: %{
        ".config_notice" => "summary",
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
        ~w(tickets waiting repositories cycles closed_with_pulls unplaced unplaced_projects done done_other shared),
      fields: ~w(repository state cycle order),
      states: Enum.map(Finding.states(), &to_string/1),
      shows: %{
        ".cycle_filter" => "cycles",
        ".config_notice" => "summary",
        ".closed_with_pulls" => "closed_with_pulls",
        ".waiting_card" => "waiting",
        "tickets" => "tickets",
        ".question_line" => "waiting",
        "unplaced" => "unplaced",
        "done" => "done",
        "shared" => "shared"
      }
    },
    %{
      name: "tasks",
      address: "/tasks",
      read: {Jobs, :tasks},
      about:
        "What Koba does at fixed times: the reviews and the regular reads with their last run, the warnings, " <>
          "and the queue",
      parts: ~w(warnings queue lanes reviews reads),
      fields: [],
      shows: %{
        ".no_work_here" => "summary",
        ".config_notice" => "summary",
        ".task_alerts" => "warnings",
        ".task_queue" => "queue",
        "project-reviews" => "reviews",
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
        ".no_work_here" => "summary",
        ".task_alerts" => "warnings",
        ".task_queue" => "queue",
        "workflow" => "summary",
        "trace" => "pieces",
        "metrics" => "checks",
        "code" => "code",
        "projects" => "projects",
        "runs" => "runs"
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
      name: "errors",
      address: "/tasks",
      read: {Jobs, :errors},
      about:
        "What failed in all tasks, the newest first. The same failure on many days is one finding, with its " <>
          "first and last time, its count, and the end of its log. A finding is closed when the check passes",
      parts: ~w(findings runs),
      fields: ~w(repository state check),
      states: ~w(open closed all),
      shows: %{}
    }
  ]

  def all, do: @pages
  def names, do: Enum.map(@pages, & &1.name)

  @doc "Checks the arguments. The text of an error never has a value of the request."
  def check(fields) when fields == %{}, do: {:ok, fields}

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
  defp help("order", _page), do: "priority or date"
  defp help("offset", _page), do: "a number that is not negative"
  defp help(name, _page) when name in ~w(run item), do: "the number of an ID"
  defp help(_name, _page), do: "a text with at most #{@longest} characters"
end
