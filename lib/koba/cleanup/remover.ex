defmodule Koba.Cleanup.Remover do
  @moduledoc """
  Removes what a ticket left on this computer: a worktree, a branch, or only the build output (#5).

  A removal has two parts. `preview/2` reads the items of a ticket again and says for each one what can go,
  with the ignored files that are not build output. A person reads that and confirms it by the name of each
  item. `remove/3` then reads each confirmed item one more time, directly before its removal, and it refuses
  an item that changed after the confirmation.

  Koba removes a worktree and its branch only when all of these are true:

  - the clone has the remote `origin`, and Git could read it now;
  - `Koba.Cleanup.verdict/1` says "safe": the remote or a merged pull request has each commit, no file
    changed, and no program works in the folder;
  - no run of Koba that is not done has this folder;
  - Git gave the list of the ignored files, and the confirmation named each one;
  - the branch is at the commit that the confirmation was for;
  - the measurements of the place are in the DuckDB file of this Koba (`Koba.Analytics.Seal`).

  Git removes the worktree without `--force`, so Git itself refuses a folder with a changed or new file. The
  report has the commit of each removed branch, and `git branch NAME COMMIT` makes the branch again while
  Git still has the commit.

  Build output can go from a worktree that is not safe, because a build makes it again. It must be a folder
  with a name of `Koba.Cleanup.Disk.build/0` that Git ignores and that has no file of Git.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Analytics.Seal
  alias Koba.Cleanup
  alias Koba.Cleanup.Disk
  alias Koba.{Command, Repo, ServerMode, Work, Workspace}

  @doc """
  What can go for a ticket of a repository, read now. `number` is nil for the work with no ticket number in
  its name. It gives `{:ok, plan}` or `{:error, text}`.
  """
  def preview(repository, number) do
    with :ok <- here(),
         {:ok, directory} <- clone(repository),
         {:ok, saved} <- saved(repository, number),
         :ok <- remote(directory) do
      fresh = Cleanup.fresh(repository, saved)

      {:ok,
       %{
         repository: repository,
         number: number,
         read_at: DateTime.utc_now(:second),
         entries: Enum.map(saved, &entry(directory, &1, fresh))
       }}
    end
  end

  @doc """
  Removes the entries of a plan that `names` has. `mode` is `:all` for the worktree and the branch, or
  `:build` for only the build output. It gives `{:ok, report}` or `{:error, text}`. The report has one line
  for each name, with what went and what stayed, and why.
  """
  def remove(plan, names, mode) when mode in [:all, :build] do
    with :ok <- here(),
         {:ok, directory} <- clone(plan.repository),
         :ok <- remote(directory) do
      confirmed = Enum.filter(plan.entries, &(&1.name in names))
      lines = Enum.map(confirmed, &line(directory, plan.repository, &1, mode))

      # The sizes of the page are from the last read of the disk, so a new read follows.
      if Enum.any?(lines, &(&1.done != [])),
        do: Task.Supervisor.start_child(Koba.Work.Programs, &Cleanup.read_disk/0)

      {:ok,
       %{
         repository: plan.repository,
         number: plan.number,
         mode: mode,
         at: DateTime.utc_now(:second),
         lines: lines,
         freed_kb: lines |> Enum.map(& &1.freed_kb) |> Enum.sum(),
         unknown: for(name <- names, name not in Enum.map(confirmed, & &1.name), do: name)
       }}
    end
  end

  @doc "The text of a plan for a confirmation: each item with what goes, and the ignored files by name."
  def text(plan, mode) do
    plan.entries
    |> Enum.filter(&can?(&1, mode))
    |> Enum.map_join("\n", fn entry ->
      case mode do
        :all -> "#{entry.name}: #{Enum.join(parts(entry), ", ")}#{ignored_text(entry.ignored)}"
        :build -> "#{entry.name}: the build output #{Enum.join(entry.build_names, ", ")}"
      end
    end)
  end

  @doc "If this entry can go in this mode."
  def can?(%{can: :all} = entry, :build), do: entry.build != []
  def can?(%{can: can}, mode), do: can == mode

  @doc "What goes with an entry in the mode `:all`: the worktree, the branch, or both."
  def parts(entry) do
    Enum.filter(
      [entry.folder && "the worktree", entry.branch && "the branch #{entry.branch}"],
      & &1
    )
  end

  defp ignored_text([]), do: ""

  defp ignored_text(files),
    do: ", with these ignored files that nothing can make again: #{Enum.join(files, ", ")}"

  defp here, do: if(ServerMode.on?(), do: {:error, ServerMode.text()}, else: :ok)

  defp clone(repository) do
    case Workspace.clone(repository) do
      "" <> directory -> {:ok, directory}
      _ -> {:error, "This computer has no clone of #{repository}."}
    end
  end

  defp saved(repository, number) do
    case Cleanup.items(repository, number) do
      [] -> {:error, "The last read of the disk has nothing of this ticket on this computer."}
      items -> {:ok, items}
    end
  end

  # Without a remote that answers now, Koba cannot know that the work is in another place.
  defp remote(directory) do
    options = [
      timeout: 120,
      env: Work.environment() ++ [{"GIT_TERMINAL_PROMPT", "0"}, {"SSH_ASKPASS_REQUIRE", "never"}]
    ]

    case git(directory, ~w(remote)) do
      {names, 0} ->
        if "origin" in String.split(names, "\n", trim: true) do
          case Command.run(["git", "-C", directory, "fetch", "--quiet", "origin"], options) do
            {_, 0} ->
              :ok

            {text, _} ->
              {:error,
               "Koba removes nothing, because Git could not read the remote now. #{short(text)}"}
          end
        else
          {:error, "Koba removes nothing, because this clone has no remote with the name origin."}
        end

      {text, _} ->
        {:error, "Koba removes nothing, because Git gave no answer. #{short(text)}"}
    end
  end

  # One entry of a plan, from the read of now. `saved` is the item of the last read of the disk.
  defp entry(directory, saved, fresh) do
    name = saved["folder"] || saved["branch"]
    key = {saved["branch"], saved["folder"]}

    case Enum.find(fresh, &({&1["branch"], &1["folder"]} == key)) do
      nil ->
        %{
          name: name,
          branch: saved["branch"],
          folder: saved["folder"],
          path: nil,
          tip: nil,
          kb: 0,
          build_kb: 0,
          can: :nothing,
          reasons: ["it is not on this computer any more"],
          ignored: [],
          build: [],
          build_names: [],
          item: saved
        }

      item ->
        path = item["folder"] && Path.expand(item["folder"], directory)
        ignored = path && Disk.ignored(path)
        build = (path && Disk.build_folders(path)) || []
        working? = path != nil and working?(path)

        reasons =
          verdict_reasons(item) ++
            if(path && ignored == nil, do: ["Git gave no list of the ignored files"], else: []) ++
            if(working?, do: ["a run of Koba that is not done has this folder"], else: []) ++
            if(item["tip"] == nil, do: ["Git gave no commit for it"], else: []) ++
            if(path && path == Path.expand(directory),
              do: ["it is the main folder of the clone"],
              else: []
            )

        can =
          cond do
            reasons == [] -> :all
            build != [] and item["in_use"] == false and not working? -> :build
            true -> :nothing
          end

        %{
          name: name,
          branch: item["branch"],
          folder: item["folder"],
          path: path,
          tip: item["tip"],
          kb: item["kb"] || 0,
          build_kb: item["build_kb"] || 0,
          can: can,
          reasons: reasons,
          ignored: ignored || [],
          build: build,
          build_names: Enum.map(build, &Path.relative_to(&1, path)),
          item: saved
        }
    end
  end

  defp verdict_reasons(item) do
    case Cleanup.verdict([item]) do
      {:safe, []} -> []
      {_, reasons} -> reasons
    end
  end

  # A run that is not done has the absolute path of its worktree.
  defp working?(path) do
    Repo.exists?(from r in Work.Run, where: is_nil(r.finished_at) and r.folder == ^path)
  end

  # The removal of one confirmed entry. It reads the entry again first, and a change keeps the entry.
  defp line(directory, repository, entry, mode) do
    now = entry(directory, entry.item, Cleanup.fresh(repository, [entry.item]))

    case refusal(entry, now, mode) do
      nil -> act(directory, now, mode)
      reason -> kept(now, reason)
    end
  end

  defp refusal(_entry, %{can: :nothing} = now, _mode), do: Enum.join(now.reasons, ", ")
  defp refusal(_entry, %{can: :build} = now, :all), do: Enum.join(now.reasons, ", ")
  defp refusal(_entry, %{build: []}, :build), do: "it has no build output that can go"

  defp refusal(entry, now, :all) do
    cond do
      now.tip != entry.tip ->
        "it is at another commit than at the confirmation"

      now.ignored -- entry.ignored != [] ->
        "it has an ignored file that the confirmation did not name: " <>
          Enum.join(now.ignored -- entry.ignored, ", ")

      true ->
        nil
    end
  end

  defp refusal(entry, now, :build) do
    if now.build -- entry.build != [],
      do: "it has build output that the confirmation did not name",
      else: nil
  end

  defp act(directory, entry, :all) do
    with :ok <- measurements(entry),
         {:ok, worktree} <- worktree(directory, entry),
         {:ok, branch} <- branch(directory, entry) do
      %{
        name: entry.name,
        done: worktree ++ branch,
        kept: nil,
        freed_kb: entry.kb,
        branch: entry.branch,
        tip: entry.tip
      }
    else
      {:error, text} -> kept(entry, text)
      # The worktree went, and the branch stayed.
      {:partly, done, text} -> %{kept(entry, text) | done: done, freed_kb: entry.kb}
    end
  end

  defp act(_directory, entry, :build) do
    results =
      for folder <- entry.build do
        # The folder is below the worktree, Git ignores it, and it has no file of Git: `Disk.build_folders/1`.
        case Command.run(["rm", "-rf", "--", folder], timeout: 300) do
          {_, 0} -> {:ok, Path.relative_to(folder, entry.path)}
          {text, _} -> {:error, "#{Path.relative_to(folder, entry.path)}: #{short(text)}"}
        end
      end

    done = for {:ok, name} <- results, do: "removed the build output #{name}"
    failed = for {:error, text} <- results, do: text

    %{
      name: entry.name,
      done: done,
      kept: if(failed != [], do: "the system did not remove " <> Enum.join(failed, ", ")),
      freed_kb: if(failed == [], do: entry.build_kb, else: 0),
      branch: entry.branch,
      tip: entry.tip
    }
  end

  defp kept(entry, reason) do
    %{
      name: entry.name,
      done: [],
      kept: reason,
      freed_kb: 0,
      branch: entry.branch,
      tip: entry.tip
    }
  end

  # The measurements of a place go into the file of this Koba before the place goes away (#148).
  defp measurements(%{path: nil}), do: :ok

  defp measurements(%{path: path}) do
    case Seal.collect(path) do
      {:ok, _count} -> :ok
      {:error, text} -> {:error, text}
    end
  end

  defp worktree(_directory, %{path: nil}), do: {:ok, []}

  defp worktree(directory, %{path: path}) do
    case git(directory, ["worktree", "remove", path], 300) do
      {_, 0} ->
        # The database, the ports, and the temporary folder of this worktree go with it (#118).
        Koba.Work.Environment.free(path)
        {:ok, ["removed the worktree"]}

      {text, _} ->
        {:error, "Git did not remove the worktree. #{short(text)}"}
    end
  end

  defp branch(_directory, %{branch: nil}), do: {:ok, []}

  # Git removes the branch only when it is still at the commit of the check.
  defp branch(directory, %{branch: branch, tip: tip, path: path}) do
    case git(directory, ["update-ref", "-d", "refs/heads/" <> branch, tip]) do
      {_, 0} ->
        git(directory, ["config", "--remove-section", "branch." <> branch])
        {:ok, ["removed the branch #{branch}, which was at the commit #{tip}"]}

      {text, _} ->
        reason = "Git did not remove the branch #{branch}. #{short(text)}"
        if path, do: {:partly, ["removed the worktree"], reason}, else: {:error, reason}
    end
  end

  defp git(directory, arguments, timeout \\ 60),
    do: Command.run(["git", "-C", directory | arguments], timeout: timeout)

  defp short(text), do: text |> String.trim() |> String.slice(0, 300)
end
