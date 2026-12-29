defmodule Koba.Walkthrough.Step do
  @moduledoc """
  The walkthrough in the steps of a ticket, and on its page (#45).

  Step 5 writes a short first version: the data, the flow, and what we can see. Step 7 writes the final
  version from the real code, and step 11 corrects it after the review. When one of these steps ends,
  `after_step/2` checks the file. A name that is not in the code stops the step: Koba marks the attempt as
  failed, with each wrong name, and the next attempt of the same step gets this text.

  Koba looks for the names only in a worktree on this computer. For a worktree on another computer, it
  checks the form, and it says that it did not look for the names.
  """

  alias Koba.{Walkthrough, Work, Workspace}
  alias Koba.Work.Attempts

  # The step, and what its walkthrough must have. A missing file is a fault only where the code is ready.
  @stages %{5 => {:first, false}, 7 => {:final, true}, 11 => {:final, true}}
  @shown 12
  @form "Write the file with these parts: \"## In short\", \"## The data\" (a table Data | Where | Writer | " <>
          "Reader | Kept | Private), \"## The flow of the data\" (one mermaid flowchart), \"## How the parts " <>
          "work together\" (two headings of three #, each with one mermaid sequenceDiagram of at most 8 parts), " <>
          "\"## What we can see\" (a table Part | Logs | Metrics | Traces | Warnings, with \"none\" where there " <>
          "is none), \"## Planned and built\", and \"## Where to look\" (at most 5 lines with `file:PATH`). Each " <>
          "diagram has a line \"Source: a recorded run\" or \"Source: the code\", and a paragraph \"Text: ...\" " <>
          "with the same content. Name each table, column, file and event as `table:NAME`, " <>
          "`column:TABLE.COLUMN`, `file:PATH`, `event:NAME`. Use example data, and no private name. A small " <>
          "change without new data, parts, or flow has only one sentence in the file."

  @doc "The text that says what a walkthrough has. A step gets it when its file is missing or wrong."
  def form, do: @form

  @doc "What a step must do for the walkthrough, for the prompt of the agent. Nil for the other steps."
  def words(run, 5) do
    "Write the first version of the walkthrough of this ticket in the file `#{Walkthrough.path(run.number)}`: " <>
      "only the parts \"The data\", \"The flow of the data\" and \"What we can see\", so the owner sees the " <>
      "design before the code. #{@form} Koba checks the file when this step ends."
  end

  def words(run, 7) do
    "At the end of this step, write the final walkthrough of this ticket in the file " <>
      "`#{Walkthrough.path(run.number)}`, from the real code and the migrations, and not from the plan. " <>
      "In \"Planned and built\", say what is different from the plan, and why. #{@form} Koba checks that " <>
      "each name is in the code. A wrong name stops this step."
  end

  def words(run, 11) do
    "When your correction changes the data, the flow, or the parts, correct the walkthrough " <>
      "`#{Walkthrough.path(run.number)}` also. Koba checks that each name of it is in the code."
  end

  def words(_run, _step), do: nil

  @doc "If a step without a walkthrough fails. A test turns it off with `config :koba, walkthrough_needed: false`."
  def needed?, do: Application.get_env(:koba, :walkthrough_needed, true) == true

  @doc """
  Checks the walkthrough after an attempt of an agent ended well. Gives `:ok`, or `{:failed, attempt}` when
  Koba marked the attempt as failed. An error of the check itself never stops a step.
  """
  def after_step(run, %{state: "done", step: step, kind: kind} = attempt)
      when is_map_key(@stages, step) and kind not in ["program", "owner"] do
    {stage, needed?} = @stages[step]

    case verdict(run, stage, needed?) do
      :ok -> :ok
      {:error, text} -> {:failed, fail(attempt, text)}
    end
  rescue
    error ->
      require Logger
      Logger.warning("Koba could not check a walkthrough: #{Exception.message(error)}")
      :ok
  end

  def after_step(_run, _attempt), do: :ok

  defp verdict(run, stage, needed?) do
    path = Walkthrough.path(run.number)

    case text(run, path) do
      {:ok, text} ->
        options = [stage: stage, folder: folder(run), private: private(run.repository)]

        case Walkthrough.check(text, options) do
          {:ok, _walkthrough} ->
            :ok

          {:error, errors, _walkthrough} ->
            more = length(errors) - @shown

            {:error,
             "The walkthrough #{path} is not correct. " <>
               Enum.join(Enum.take(errors, @shown), " ") <>
               if(more > 0, do: " And #{more} more.", else: "") <> " Correct the file."}
        end

      :missing when needed? ->
        if needed?(),
          do: {:error, "The walkthrough #{path} is missing. #{@form}"},
          else: :ok

      _ ->
        :ok
    end
  end

  defp fail(attempt, text) do
    handoff = Map.put(attempt.handoff || %{}, "summary", text)
    Attempts.update(attempt, state: "failed", message: text, handoff: handoff)
  end

  # The file of the worktree. `:unknown` when Koba cannot say if it is there.
  defp text(%{server: nil} = run, path) do
    case folder(run) do
      nil ->
        :unknown

      folder ->
        case File.read(Path.join(folder, path)) do
          {:ok, text} -> {:ok, text}
          {:error, :enoent} -> if(File.dir?(folder), do: :missing, else: :unknown)
          _ -> :unknown
        end
    end
  end

  defp text(run, path) do
    full = [run.clone, run.folder, path] |> Path.join() |> String.replace_prefix("~/", "")

    case Work.file(run, full) do
      {:ok, text} -> {:ok, text}
      _ -> :unknown
    end
  end

  @doc "The folder of the worktree of a run on this computer, or nil."
  def folder(%{server: nil, clone: "" <> clone, folder: "" <> folder}) do
    clone =
      case clone do
        "~/" <> rest -> Path.join(Work.home(), rest)
        other -> Path.expand(other)
      end

    Path.expand(folder, clone)
  end

  def folder(_run), do: nil

  # The names of the private repositories, when this repository is public.
  defp private(repository) do
    if Workspace.public?(repository) do
      for entry <- Workspace.config()["repositories"] || [],
          name = entry["repository"],
          is_binary(name) and not Workspace.public?(name),
          word <- [name, name |> String.split("/") |> List.last()],
          String.length(word) > 5,
          uniq: true,
          do: word
    else
      []
    end
  rescue
    _ -> []
  end

  @doc """
  The walkthrough of a ticket for its page and for the API, or nil. It comes from the worktree of the newest
  run on this computer, or from the clone of the repository. A page load starts no program, so it does not
  look for the names again.
  """
  def read(repository, number, runs) do
    path = Walkthrough.path(number)

    places =
      Enum.filter(Enum.map(Enum.take(runs, 3), &folder/1), & &1) ++
        List.wrap(Workspace.clone(repository))

    Enum.find_value(places, fn folder ->
      with {:ok, text} <- File.read(Path.join(folder, path)) do
        {_, walkthrough} = result(Walkthrough.check(text, stage: :final))

        %{
          path: path,
          walkthrough: walkthrough,
          commit: commit(runs)
        }
      else
        _ -> nil
      end
    end)
  rescue
    _ -> nil
  end

  defp result({:ok, walkthrough}), do: {:ok, walkthrough}
  defp result({:error, _errors, walkthrough}), do: {:error, walkthrough}

  # The newest commit that a step of these runs gave. The links of "Where to look" go to it.
  defp commit(runs) do
    runs
    |> Enum.take(1)
    |> Enum.find_value(fn run ->
      run
      |> Attempts.list()
      |> Enum.reverse()
      |> Enum.find_value(fn attempt ->
        commit = (attempt.handoff || %{})["commit"] || (attempt.proof || %{})["commit"]
        if is_binary(commit) and commit =~ ~r/\A[0-9a-f]{7,40}\z/, do: commit
      end)
    end)
  end

  @doc "The address of a file at a commit on GitHub, or nil when Koba cannot make it."
  def link(repository, commit, path) do
    if is_binary(commit) and repository =~ ~r{\A[\w.-]+/[\w.-]+\z} and
         Path.type(path) == :relative and ".." not in Path.split(path),
       do: "https://github.com/#{repository}/blob/#{commit}/#{path}"
  end

  @doc "The source of a draft of a ticket for one gap of a walkthrough. See `Koba.Planner.Source`."
  def gap_source(repository, number, gap) do
    digest = :crypto.hash(:sha256, gap.text) |> Base.encode16(case: :lower) |> binary_part(0, 12)
    [owner, name] = String.split(repository, "/", parts: 2)

    %{
      key: "walkthrough:#{String.downcase(repository)}##{number}:#{digest}",
      kind: "gap of a walkthrough",
      repository: repository,
      title: gap.text,
      text: "The walkthrough of #{repository}##{number} names this gap.",
      time: DateTime.utc_now(:second),
      evidence: gap.text,
      path: "/tickets/#{owner}/#{name}/#{number}"
    }
  end
end
