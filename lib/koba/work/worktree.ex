defmodule Koba.Work.Worktree do
  @moduledoc """
  Looks if the worktree of a run is still on its computer. Only a clear answer is `"gone"`: Koba sees the clone,
  and the folder is not there. A computer that sleeps, or a disk that is not connected, gives `"unknown"`. A look
  opens nothing in Rex. See `docs/specs/k90-one-true-state.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Rex, Run}

  @doc "Looks now, and saves the answer. Gives the run."
  def look(run) do
    state = state(run)

    if state == run.worktree do
      run
    else
      changes = [worktree: state, worktree_at: DateTime.utc_now()]

      # Only these fields: a look is no change of the work, and another process can change the run now.
      Repo.update_all(from(r in Run, where: r.id == ^run.id), set: changes)
      Work.broadcast()
      struct!(run, changes)
    end
  end

  @doc "The error for a message, a step, or an answer, or nil when the work can go on."
  def refusal(run) do
    if look(run).worktree == "gone", do: gone(run)
  end

  @doc "The words when the worktree is not there."
  def gone(run),
    do: "The worktree #{run.folder} is gone. Use \"Start again\" on the page of the ticket."

  defp state(run) do
    if made?(run), do: there(run), else: "unknown"
  end

  # The first start makes the worktree, so before that a missing folder is no loss.
  defp made?(%{mode: "steps"} = run),
    do: Enum.any?(Attempts.list(run), &(&1.kind != "owner" and &1.handoff != nil))

  defp made?(run), do: Work.talked?(run)

  defp there(%{server: nil} = run) do
    clone = full(run.clone)

    cond do
      File.dir?(Path.expand(run.folder, clone)) -> "here"
      File.exists?(Path.join(clone, ".git")) -> "gone"
      true -> "unknown"
    end
  end

  # Rex can only copy a file. The text of an error does not say enough, so the clone must answer between two
  # tries that do not find the worktree.
  defp there(run) do
    folder = Path.join(run.clone, run.folder)
    clone? = fn -> there?(run, Path.join(run.clone, ".git/HEAD")) end

    cond do
      there?(run, Path.join(folder, ".git")) -> "here"
      not clone?.() -> "unknown"
      there?(run, Path.join(folder, ".git")) -> "here"
      clone?.() -> "gone"
      true -> "unknown"
    end
  end

  defp there?(run, path),
    do: match?({:ok, _}, Rex.read(run.server, String.replace_prefix(path, "~/", "")))

  defp full("~/" <> path), do: Path.join(Work.home(), path)
  defp full(path), do: Path.expand(path)
end
