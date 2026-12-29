defmodule Koba.Tasks.Entry do
  @moduledoc """
  The entries of `tasks` in `koba.json` that have a "kind". An entry without one is a review.

  - "owner" runs a `mise` task of a repository with the environment of the owner. See `Koba.Tasks.Owner`.
  - "dependabot" solves the Dependabot pull requests of a repository together. See `Koba.Dependabot`.
  """

  alias Koba.Tasks.Schedule

  @common %{"id" => nil, "name" => nil, "kind" => nil, "repository" => nil, "schedule" => nil}

  @kinds %{
    "owner" =>
      Map.merge(@common, %{
        # The name of the mise task. The page and the API cannot change it.
        "task" => nil,
        # The time limit of one run.
        "limit_minutes" => 10,
        # The names of the variables that the task gets. `HOME` and `PATH` are always there.
        "variables" => [],
        # If an agent can read the cleaned output through the API and MCP.
        "agents_read" => false,
        "output" => "text",
        # A model without tools writes a summary of the cleaned output.
        "summary" => false,
        "model" => "claude-opus-5-6"
      }),
    "dependabot" =>
      Map.merge(@common, %{
        # Koba then builds the branch and the report, and writes nothing to GitHub.
        "dry_run" => false,
        # A version must have this age in days. A security correction does not wait.
        "wait_days" => 0,
        "checks" => ["checks"],
        "model" => "claude-opus-5-6"
      })
  }

  # Koba never gives its own keys to a task.
  @own ~r/\A(KOBA_|OSHABERI_|LINEAR_API_KEY|SECRET_KEY_BASE\z|DATABASE_URL\z|RELEASE_COOKIE\z)/

  def kinds, do: Map.keys(@kinds)

  @doc "Fills the values that an entry does not have. `review` has the defaults of a review."
  def defaults(%{"kind" => kind} = entry, _review) when is_map_key(@kinds, kind),
    do: Map.merge(@kinds[kind], entry)

  def defaults(entry, review), do: Map.merge(review, entry)

  @doc "Gives `:ok`, or `{:error, text}` with the field that is wrong."
  def validate(%{"id" => id, "kind" => kind} = entry) when is_map_key(@kinds, kind) do
    label = "tasks: #{id}"
    entry = defaults(entry, %{})
    unknown = Map.keys(entry) -- Map.keys(@kinds[kind])

    cond do
      unknown != [] ->
        {:error, "#{label}: unknown field #{inspect(hd(unknown))}"}

      not (is_binary(id) and id =~ ~r/\A[a-z0-9][a-z0-9-]*\z/) or String.starts_with?(id, "read-") ->
        {:error, ~s(#{label}: id can have small letters, digits, and "-", without "read-")}

      not (is_binary(entry["name"]) and entry["name"] != "") ->
        {:error, "#{label}: name must be text"}

      not (is_binary(entry["repository"]) and entry["repository"] =~ ~r{\A[\w.-]+/[\w.-]+\z}) ->
        {:error, "#{label}: repository must be owner/name"}

      entry["schedule"] != nil and Schedule.validate(entry["schedule"]) != :ok ->
        {:error, message} = Schedule.validate(entry["schedule"])
        {:error, "#{label}: schedule #{message}"}

      not (is_binary(entry["model"]) and entry["model"] =~ ~r/\Aclaude-[\w.-]+\z/) ->
        {:error, ~s(#{label}: model must be a Claude model, such as "claude-opus-5-6")}

      true ->
        kind(kind, entry, label)
    end
  end

  def validate(%{"id" => id, "kind" => kind}),
    do:
      {:error,
       "tasks: #{id}: this Koba does not know the kind #{inspect(kind)}. It knows #{Enum.join(kinds(), " and ")}. " <>
         "A newer Koba can be necessary"}

  def validate(_entry), do: {:error, ~s(tasks: an item with "kind" needs "id")}

  defp kind("owner", entry, label) do
    cond do
      # A name that starts with "-" would be an option of mise.
      not (is_binary(entry["task"]) and entry["task"] =~ ~r/\A[a-z0-9][\w:.-]*\z/i) ->
        {:error, "#{label}: task must be the name of a mise task"}

      entry["limit_minutes"] not in 1..120 ->
        {:error, "#{label}: limit_minutes must be a number from 1 to 120"}

      not (is_list(entry["variables"]) and
               Enum.all?(entry["variables"], &(is_binary(&1) and &1 =~ ~r/\A[A-Z_][A-Z0-9_]*\z/))) ->
        {:error, "#{label}: variables must be a list of names, such as SENTRY_AUTH_TOKEN"}

      own = Enum.find(entry["variables"], &(&1 =~ @own)) ->
        {:error, "#{label}: #{own} is a key of Koba, and a task cannot get it"}

      not is_boolean(entry["agents_read"]) or not is_boolean(entry["summary"]) ->
        {:error, "#{label}: agents_read and summary must be true or false"}

      entry["output"] not in ~w(text markdown json) ->
        {:error, ~s(#{label}: output must be "text", "markdown", or "json")}

      true ->
        :ok
    end
  end

  defp kind("dependabot", entry, label) do
    check? = &(is_binary(&1) and &1 =~ ~r/\A[a-z0-9][\w:.-]*\z/i)

    cond do
      not is_boolean(entry["dry_run"]) ->
        {:error, "#{label}: dry_run must be true or false"}

      entry["wait_days"] not in 0..365 ->
        {:error, "#{label}: wait_days must be a number from 0 to 365"}

      not (is_list(entry["checks"]) and Enum.all?(entry["checks"], check?)) ->
        {:error, "#{label}: checks must be a list of names of mise tasks"}

      true ->
        :ok
    end
  end
end
