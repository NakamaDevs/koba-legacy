defmodule Koba.Releases.Program do
  @moduledoc """
  The program of one part of a release task. `priv/work/detach.pl` keeps it, so it goes on without Koba, and a new
  Koba finds it by its folder: `~/.koba/releases/ID/PART-N/`. See `docs/specs/k86-release-in-the-queue.md`.
  """

  alias Koba.{Command, Releases, Work}
  alias Koba.Releases.Commands
  alias Koba.Tasks.Checks
  alias Koba.Work.Rex

  # detach.pl gives this status when the program has no result.
  @lost 3
  @changed 12
  @hour 60 * 60
  # The check of a large repository, and a `pre-push` hook that runs it again, need hours. The local update waits
  # for the work of the owner.
  @limits %{
    "check" => 4 * @hour,
    "build" => 4 * @hour,
    "push" => 4 * @hour,
    "local" => 7 * 24 * @hour
  }
  @limit div(@hour, 2)
  # The end of a log for a page.
  @log 20_000

  @doc """
  Starts the program of this part, or attaches to it, and waits for its end. Gives the status of
  `priv/work/release.pl`, or `:lost`, and its result.
  """
  def run(task, part) do
    folder = folder(task, part)

    if File.exists?(Path.join(folder, "claim")) do
      wait(folder, part)
    else
      with :ok <- current(task, part),
           {:ok, input} <- input(task, part) do
        prepare(folder, input)
        tab = Elixir.Task.async(fn -> tab(task, part, folder) end)
        result = wait(folder, part)
        Elixir.Task.yield(tab, :timer.seconds(30)) || Elixir.Task.shutdown(tab, :brutal_kill)
        result
      else
        {:changed, text} -> {@changed, %{"text" => text}}
        {:error, text} -> {1, %{"text" => text}}
      end
    end
  end

  defp root(task), do: Path.join([Work.home(), ".koba/releases", task.id])
  defp tree(task), do: Path.join(root(task), "tree")
  defp folder(task, part), do: Path.join(root(task), "#{part}-#{task.parts[part]["n"]}")

  # The first try comes directly after the version commit. Later, the default branch can have a new commit.
  defp current(%{parts: parts} = task, part) when part in ~w(check build push) do
    with true <- parts[part]["n"] > 1,
         {:ok, folder, ref} <- Commands.branch(task.repository),
         :ok <- Commands.fetch(folder, ref),
         commit when commit != task.base <- Commands.commit(folder, ref),
         # A push can lose its answer after the server took the commit.
         false <- Commands.has?(folder, task.commit, commit) do
      {:changed, "The default branch changed, so the release starts again with its version."}
    else
      # Without an answer of the server, the push finds the change.
      _ -> :ok
    end
  end

  defp current(_task, _part), do: :ok

  defp input(task, "version") do
    with {:ok, folder, ref} <- Commands.branch(task.repository),
         :ok <- Commands.fetch(folder, ref),
         {:ok, commands} <- Commands.read(folder, ref) do
      {:ok, input(task, folder, ref, %{base: Commands.commit(folder, ref), commands: commands})}
    end
  end

  defp input(task, _part) do
    with {:ok, folder, ref} <- Commands.branch(task.repository),
         do:
           {:ok,
            input(task, folder, ref, Map.take(task, ~w(base commands commit version notes)a))}
  end

  defp input(task, folder, "refs/remotes/origin/" <> main, more),
    do:
      %{clone: folder, tree: tree(task), main: main}
      |> Map.put(:github_account, Koba.GitHub.Token.account())
      |> Map.merge(more)

  # The programs of this Koba, because the local update of Koba can replace them.
  defp prepare(folder, input) do
    File.mkdir_p!(folder)
    for name <- ~w(work/release.pl work/action.sh work/detach.pl run.pl), do: copy(name, folder)
    File.write!(Path.join(folder, "input.json"), Jason.encode!(input))
  end

  defp copy(name, folder) do
    source = Application.app_dir(:koba, Path.join("priv", name))
    File.cp!(source, Path.join(folder, Path.basename(name)))
  end

  # detach.pl starts the program only one time, also when two processes ask.
  defp wait(folder, part) do
    seconds = Map.get(@limits, part, @limit)
    program = ["perl", file(folder, "release.pl"), part, folder]
    words = ["run", folder, file(folder, "run.pl"), to_string(seconds)] ++ program

    case detach(folder, words, seconds + 60) do
      {_, 0} ->
        {folder |> file("status") |> File.read!() |> String.trim() |> String.to_integer(),
         result(folder)}

      # Only this wait ended. The program has its own limit.
      {_, 124} ->
        wait(folder, part)

      {_, @lost} ->
        # It never starts after this, and its tab ends.
        detach(folder, ["seal", folder], 20)
        {:lost, %{}}

      {output, status} ->
        raise "detach.pl ended with status #{status}. #{output}"
    end
  end

  defp detach(folder, words, timeout),
    do:
      Command.run(["perl", file(folder, "detach.pl") | words],
        timeout: timeout,
        env: Work.environment()
      )

  defp result(folder) do
    with {:ok, text} <- File.read(file(folder, "result.json")),
         {:ok, %{} = result} <- Jason.decode(text) do
      result
    else
      _ -> %{}
    end
  end

  defp file(folder, name), do: Path.join(folder, name)

  # The tab only shows the log, so nothing waits for it, and an error of Rex changes nothing.
  defp tab(task, part, folder) do
    if Work.setting().place == "rex" do
      place = %{session: task.session, server: nil}
      label = "release-" <> Path.basename(task.repository)
      command = ["perl", file(folder, "release.pl"), "show", folder]

      with {:ok, session, _window, _block} <-
             Rex.tab(place, label, Releases.Task.title(part), command),
           do: Releases.session(task, session)
    end
  end

  @doc "For what the local update waits now, or nil."
  def waits(task) do
    case File.read(file(folder(task, "local"), "waits")) do
      {:ok, text} ->
        "The local update waits, because a restart would end work. #{Checks.clean(text)}"

      _ ->
        nil
    end
  end

  @doc "The end of the log of a part, or nil."
  def log(task, part) do
    with %{"n" => n} when n > 0 <- task.parts[part],
         {:ok, text} <- task |> folder(part) |> file("output") |> File.read() do
      text |> Checks.clean() |> String.slice(-@log, @log) || Checks.clean(text)
    else
      _ -> nil
    end
  end

  @doc "Removes the worktree of a release that ended. The logs stay."
  def clean(task) do
    with true <- File.exists?(tree(task)),
         {:ok, folder} <- Work.folder(task.repository) do
      git = ["git", "-C", folder, "worktree"]
      Command.run(git ++ ["remove", "--force", "--force", tree(task)], timeout: 120)
      Command.run(git ++ ["prune"], timeout: 120)
    end

    :ok
  end
end
