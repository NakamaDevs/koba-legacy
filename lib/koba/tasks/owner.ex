defmodule Koba.Tasks.Owner do
  @moduledoc """
  A task of the owner: one `mise` task of a repository, with the environment of the owner. It is an entry of
  `tasks` in `koba.json` with the kind "owner", and only this file names the repository, the task, and the
  variables. The page and the API cannot give a command or an argument.

  The task runs in Koba's own copy, at a commit of the default branch of the server. It gets `HOME`, `PATH`,
  and the variables that the entry names, and no key of Koba. A program with the `HOME` of the owner can read
  the sign-ins there, so only a person starts such a task: `Koba.Api.Actions.Jobs.run/1` refuses it, and a Koba
  on a server has none.
  """

  alias Koba.{Command, ServerMode, Workspace}
  alias Koba.Tasks.{Catalog, Checks, Program, Writer}

  # The output that Koba keeps, in characters.
  @kept 100_000

  @steps [
    {"copy", "Get the default branch"},
    {"program", "Run the task"},
    {"summary", "Write the summary"}
  ]

  def tasks do
    for %{"kind" => "owner"} = entry <- Workspace.config()["tasks"] do
      Map.merge(entry, %{
        "about" =>
          "Runs mise run #{entry["task"]} of #{entry["repository"]} with your sign-ins. Only you can start it.",
        "steps" => @steps,
        "source" => "lib/koba/tasks/owner.ex"
      })
    end
  end

  def folder, do: Path.join(to_string(:filename.basedir(:user_cache, "koba")), "owner")

  @doc "The names of the variables of the entry that this Koba does not have."
  def missing(task), do: Enum.reject(task["variables"], &System.get_env/1)

  def run(run, task) do
    repository = task["repository"]
    copy = Path.join(folder(), String.replace(repository, "/", "--"))

    with false <- ServerMode.on?(),
         {:ok, _, commit} <-
           Program.step(run, "copy", fn _ -> copy(repository, task["task"], copy) end),
         {:ok, _, output} <-
           Program.step(run, "program", fn _ -> program(run, task, copy, commit) end) do
      summary(run, task, output)
      :ok
    else
      true -> {:error, ServerMode.text()}
      {:error, text} -> {:error, text}
    end
  end

  # The copy has only what the default branch of the server has. Another branch never runs.
  defp copy(repository, name, copy) do
    with %{"commits" => _} <-
           Checks.run(repository, [], DateTime.utc_now(), fn _ -> :ok end, folder: folder()),
         {:ok, tasks} <- Catalog.tasks(copy),
         true <- Enum.any?(tasks, &(&1["name"] == name)) do
      commit =
        case Command.run(~w(git rev-parse --short HEAD), cd: copy, timeout: 30) do
          {text, 0} -> String.trim(text)
          _ -> "not known"
        end

      {:ok, "Commit #{commit} of the default branch", commit}
    else
      %{"error" => text} -> {:error, text}
      false -> {:error, "The default branch does not have the mise task #{name}"}
      {:error, text} -> {:error, Checks.short(to_string(text))}
      _ -> {:error, "Koba could not read the mise tasks of the copy"}
    end
  end

  defp program(run, task, copy, commit) do
    given = for name <- task["variables"], value = System.get_env(name), do: {name, value}
    limit = task["limit_minutes"]
    started = System.monotonic_time(:second)

    # Not `nice`: the owner waits for this result.
    {output, status} =
      Command.run(["mise", "run", task["task"]],
        cd: copy,
        timeout: limit * 60,
        longest: @kept * 4,
        env: [{"MISE_TRUSTED_CONFIG_PATHS", copy}, {"MISE_YES", "1"}, {"NO_COLOR", "1"}] ++ given
      )

    output = clean(output, given)

    Program.keep(run, %{
      "output" => output,
      "format" => task["output"],
      "status" => status,
      "commit" => commit,
      "seconds" => System.monotonic_time(:second) - started,
      "variables" => Enum.map(given, &elem(&1, 0)),
      "missing" => missing(task)
    })

    case status do
      0 -> {:ok, "#{String.length(output)} characters", output}
      124 -> {:error, "The task did not end in #{limit} minutes. Koba ended it and its children"}
      status -> {:error, "The task ended with the exit status #{status}"}
    end
  end

  @doc "Removes what looks like a key, and each value of a variable that the task got. The end stays."
  def clean(output, given) do
    given
    |> Enum.map(&elem(&1, 1))
    # A short value, such as "1", is in many words.
    |> Enum.filter(&(String.length(&1) >= 6))
    |> Enum.sort_by(&(-String.length(&1)))
    |> Enum.reduce(output, &String.replace(&2, &1, "[removed]"))
    |> Checks.clean()
    |> String.slice(-@kept..-1//1)
  end

  # The model gets only the cleaned output, and it has no tools.
  defp summary(run, task, output) do
    if task["summary"] and output != "" do
      Program.step(run, "summary", fn _ ->
        request =
          "Write a short summary of the output of this task for its owner. Say what needs attention."

        data = %{project: task["name"], repository: task["repository"], output: output}

        case Writer.write(task["model"], request, data) do
          {:ok, text} ->
            Program.keep(run, %{"summary" => text})
            {:ok, "#{String.length(text)} characters"}

          {:error, text} ->
            {:skip, "No summary: #{text}"}
        end
      end)
    else
      Program.skip(run, ["summary"], "The entry asks for no summary")
    end
  end

  @doc "What Koba does, as text for the page."
  def code(task, "copy"),
    do:
      "git fetch https://github.com/#{task["repository"]}.git HEAD\ngit checkout --force -B main refs/remotes/origin/main"

  def code(task, "program") do
    names = Enum.join(["HOME", "PATH" | task["variables"]], ", ")

    "# With only these variables: #{names}\n# At most #{task["limit_minutes"]} minutes.\nmise run #{task["task"]}"
  end

  def code(task, "summary"),
    do:
      if(task["summary"], do: Writer.code(task["model"], "Write a short summary of the output."))
end
