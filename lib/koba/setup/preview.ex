defmodule Koba.Setup.Preview do
  @moduledoc "Preview one repository from a saved workspace read. See K58."

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Config, Flow, Repo, Work}
  alias Koba.Computers.Message
  alias Koba.Work.Run
  alias Koba.Workspace.Local

  @name ~r|\A[a-zA-Z0-9][a-zA-Z0-9-]{0,38}/(?!\.{1,2}\z)[a-zA-Z0-9_.-]{1,100}\z|

  def build(%{config_error: nil} = report, %{"repository" => name} = fields)
      when is_binary(name) do
    name = String.trim(name)

    if name =~ @name do
      saved = Config.find(report.config, name)
      clones = clones(report, name)

      with {:ok, path, reason} <- select(report, name, clones, fields["path"], saved) do
        entry = saved || %{"repository" => canonical(report, name)}
        entry = Map.put(entry, "path", path)

        with {:ok, config} <-
               Config.normalize(%{"schema_version" => 1, "repositories" => [entry]}) do
          [result] = config["repositories"]

          {:ok,
           %{
             repository: result["repository"],
             local?: path != nil,
             existing?: saved != nil,
             path: path,
             # Why Koba selected this clone by itself, or nil.
             reason: reason,
             facts: words(report, result),
             json: Jason.encode!(result, pretty: true)
           }}
        end
      end
    else
      {:error, "Enter a repository as owner/name."}
    end
  end

  def build(%{config_error: nil}, _fields), do: {:error, "Enter a repository as owner/name."}
  def build(_report, _fields), do: {:error, "Correct the workspace settings first."}

  # The entry in words: the workspace, the clone, the tracker, the default branch, the workflow, and the
  # inputs that Koba does not have (#123).
  defp words(report, entry) do
    directory = entry["path"] && Path.join(root(), entry["path"])
    clone? = directory != nil and File.exists?(Path.join(directory, ".git"))
    saved = entry["default_branch"]
    # The rule of `Koba.Workspace.default_branch/3`: the saved value, then the clone.
    branch = saved || (clone? && Local.default(directory)) || nil

    projects =
      for %{"name" => name} <- entry["linear_projects"] || [], do: "Linear project #{name}"

    github = if entry["github_issues"], do: ["GitHub issues of #{entry["repository"]}"], else: []
    tracker = github ++ projects
    flow? = entry["flow"] != nil or report.config["flow"] != nil

    stages =
      report.config
      |> Map.put("repositories", [entry])
      |> Flow.stages(entry["repository"], branch || "main")
      |> Enum.map_join(", then ", fn
        %{"kind" => "production", "name" => name} -> "the tag #{name}"
        %{"name" => name} -> "the branch #{name}"
      end)

    %{
      workspace: root(),
      clone: entry["path"],
      tracker: tracker,
      default_branch: branch,
      branch_source:
        cond do
          saved -> "from the saved entry"
          branch -> "from the clone"
          true -> nil
        end,
      workflow: stages,
      workflow_source:
        if(flow?, do: "from the settings", else: "no flow is set, so only the default branch"),
      missing:
        Enum.filter(
          [
            entry["path"] == nil && "A clone of this repository in this workspace.",
            (entry["path"] != nil and not clone? and saved == nil) &&
              "A clone that Git can read. Koba found no repository in the folder #{entry["path"]}.",
            tracker == [] && "A tracker: GitHub issues or a Linear project.",
            branch == nil &&
              "The default branch. Koba reads it from the clone, or you set default_branch."
          ],
          & &1
        )
    }
  end

  def names(report) do
    report.repositories
    |> Enum.map(& &1.repository)
    |> Enum.filter(&(is_binary(&1) and &1 =~ @name))
    |> Enum.uniq_by(&String.downcase/1)
    |> Enum.sort_by(&String.downcase/1)
  end

  def clones(report, name) when is_binary(name) do
    key = String.downcase(String.trim(name))

    for %{repository: repo, path: path} <- report.repositories,
        is_binary(repo),
        String.downcase(repo) == key,
        is_binary(path),
        uniq: true,
        do: path
  end

  def clones(_report, _name), do: []

  defp canonical(report, name) do
    key = String.downcase(name)
    Enum.find(names(report), name, &(String.downcase(&1) == key))
  end

  @doc """
  The clone that Koba selects by itself for a repository, from what the copies are now: `{:ok, path, reason}`,
  or `{:error, message}` when the copies are equal. It only reads. The problem of one repository does not
  change the answer for another one.
  """
  def selection(report, name) when is_binary(name) do
    name = String.trim(name)
    select(report, name, clones(report, name), nil, Config.find(report.config, name))
  end

  # The owner selected a clone. That always wins.
  defp select(_report, _name, clones, choice, saved) when choice not in [nil, ""] do
    with {:ok, path} <- choose(clones, choice, saved), do: {:ok, path, nil}
  end

  defp select(_report, _name, [], _choice, saved) do
    with {:ok, path} <- choose([], nil, saved), do: {:ok, path, nil}
  end

  defp select(report, name, [path], _choice, saved) do
    old = saved && saved["path"]

    cond do
      old in [nil, path] ->
        with {:ok, path} <- choose([path], path, saved), do: {:ok, path, nil}

      facts(report, name, path, saved).ticket? ->
        {:error,
         "The saved folder #{old} is gone, and #{path} is the worktree of a ticket. Choose it or make a clone."}

      true ->
        with {:ok, path} <- choose([path], path, saved) do
          {:ok, path,
           "The saved folder #{old} is not in this workspace. #{path} is the only clone, so Koba uses it " <>
             "with the saved rules, checks and trust."}
        end
    end
  end

  defp select(report, name, clones, _choice, saved) do
    all = Enum.map(clones, &facts(report, name, &1, saved))
    main = Enum.reject(all, & &1.ticket?)
    best = main |> Enum.map(&score/1) |> Enum.max(fn -> nil end)

    case Enum.filter(main, &(score(&1) == best)) do
      [winner] ->
        with {:ok, path} <- choose(clones, winner.path, saved),
             do: {:ok, path, reason(winner, all, saved)}

      [] ->
        {:error,
         "Choose one of the local clones. Each copy of #{name} is the worktree of a ticket, and such a copy " <>
           "is never the main clone."}

      equal ->
        {:error,
         "Choose one of the local clones. Koba cannot select between " <>
           "#{Enum.map_join(equal, " and ", & &1.path)}: their origin, their branch and their use by Koba are equal."}
    end
  end

  # The order of the facts is their weight: the saved entry, the origin, the branch, and the use by a run.
  defp score(facts), do: {facts.saved?, facts.origin?, facts.default?, facts.used?}

  defp reason(winner, all, saved) do
    others = Enum.reject(all, &(&1.path == winner.path))
    only = fn key -> Map.fetch!(winner, key) and not Enum.all?(others, &Map.fetch!(&1, key)) end

    causes =
      [
        only.(:saved?) && "the saved entry names it",
        only.(:origin?) && "its origin is this repository now",
        only.(:default?) && "it has the default branch #{winner.branch}",
        only.(:used?) && "the runs of Koba use it",
        Enum.any?(others, & &1.ticket?) &&
          "#{others |> Enum.filter(& &1.ticket?) |> Enum.map_join(", ", & &1.path)} is the worktree of a ticket"
      ]
      |> Enum.filter(& &1)

    reuse = if saved, do: " It keeps the saved rules, checks and trust.", else: ""
    "Koba selected #{winner.path}, because #{Enum.join(causes, ", and ")}.#{reuse}"
  end

  # What one copy is now. A copy that Koba cannot read has no fact, so it wins nothing.
  defp facts(report, name, path, saved) do
    directory = Path.join(root(), path)
    real? = File.exists?(Path.join(directory, ".git"))
    branch = real? && git(directory, ~w(symbolic-ref --short -q HEAD))
    origin = real? && git(directory, ~w(config --get remote.origin.url))
    {clones, worktrees} = runs(report, name)
    full = Path.expand(directory)

    %{
      path: path,
      branch: branch,
      saved?: real? and saved != nil and saved["path"] == path,
      origin?:
        is_binary(origin) and
          String.downcase(Local.repository(origin) || "") == String.downcase(name),
      default?: is_binary(branch) and branch != "" and branch == Local.default(directory),
      used?: full in clones,
      # In a worktree, `.git` is a file. A run of Koba also names its worktree.
      ticket?: full in worktrees or (real? and File.regular?(Path.join(directory, ".git")))
    }
  rescue
    _ ->
      %{
        path: path,
        branch: nil,
        saved?: false,
        origin?: false,
        default?: false,
        used?: false,
        ticket?: false
      }
  end

  defp root, do: Application.fetch_env!(:koba, :workspace) |> Path.expand()

  defp git(directory, words) do
    case Command.run(["git", "--no-optional-locks", "-C", directory | words], timeout: 10) do
      {output, 0} -> String.trim(output)
      _ -> nil
    end
  end

  # The clones and the worktrees of the runs of this repository, as full paths on this computer.
  defp runs(_report, name) do
    key = String.downcase(name)

    rows =
      Repo.all(
        from(r in Run,
          where: fragment("lower(?)", r.repository) == ^key and is_nil(r.server),
          where: not is_nil(r.clone) and not is_nil(r.folder),
          select: {r.clone, r.folder},
          distinct: true
        )
      )

    clones = for {clone, _} <- rows, uniq: true, do: full(clone)
    worktrees = for {clone, folder} <- rows, uniq: true, do: Path.expand(folder, full(clone))
    {clones, worktrees -- clones}
  rescue
    _ -> {[], []}
  end

  defp full("~/" <> path), do: Path.join(Work.home(), path)
  defp full(path), do: Path.expand(path)

  defp choose([], path, saved) when path in [nil, ""] do
    if saved && saved["path"],
      do: {:error, "The saved clone is missing. Check its folder and refresh the workspace."},
      else: {:ok, nil}
  end

  defp choose(paths, choice, _saved) do
    if is_binary(choice) and choice in paths and
         (choice == "." or (Message.folder?(choice) and not String.contains?(choice, "\\"))),
       do: {:ok, choice},
       else: {:error, "Choose a current clone in this workspace."}
  end
end
