defmodule Koba.Releases.Automatic do
  @moduledoc """
  The automatic mode: Koba adds one release task for a repository that has unreleased work. Only the page turns it
  on. See decisions 19 to 23 of `docs/specs/k86-release-in-the-queue.md`.
  """

  alias Koba.Releases
  alias Koba.Releases.Commands

  # Koba reads the server of an automatic repository at most one time in this time.
  @fetch_seconds 5 * 60
  @key {__MODULE__, :fetched}

  @doc "Looks at each automatic repository, and adds a release when it has unreleased work."
  def look do
    for setting <- Releases.automatic(), do: look(setting)
    :ok
  end

  defp look(setting) do
    repository = setting.repository

    case Commands.automatic(repository) do
      :ok -> Releases.problem(setting, add(repository))
      {:error, text} when is_binary(text) -> Releases.problem(setting, text)
      # The instructions of the repository have a note, or another answer that is not a yes.
      _ -> Releases.problem(setting, "Koba could not read the instructions of this repository")
    end
  end

  # Gives the reason that Koba adds nothing, or nil.
  defp add(repository) do
    tasks = Releases.of_repository(repository)

    with nil <- Enum.find(tasks, &(&1.state in ~w(waits works))),
         {:ok, folder, ref} <- Commands.branch(repository),
         :ok <- fetch(repository, folder, ref),
         commit = Commands.commit(folder, ref),
         :go <- after_failure(tasks, commit),
         true <- Commands.unreleased?(folder, ref),
         {:ok, _line} <- Releases.add(repository, %{"due" => "today"}, true) do
      nil
    else
      # More finished work joins the task that waits. Work after its start goes to the next one.
      %Releases.Task{} -> nil
      # Nothing to release.
      false -> nil
      {:wait, text} -> text
      {:error, text} when is_binary(text) -> text
      _ -> "Koba could not read the clone of this repository"
    end
  end

  # Decision 22: after a failure, Koba waits for a new commit on the default branch.
  defp after_failure(tasks, commit) do
    case Enum.find(tasks, &(&1.state in ~w(failed removed replaced))) do
      %{failed_commit: ^commit, state: "failed"} when commit != nil ->
        {:wait,
         "The last release failed. Koba adds no release until the default branch has a new commit. " <>
           "You can select \"Try again\" for the failed release."}

      %{failed_commit: ^commit} when commit != nil ->
        {:wait, "Koba adds no release until the default branch has a new commit."}

      _ ->
        :go
    end
  end

  defp fetch(repository, folder, ref) do
    key = String.downcase(repository)
    fetched = :persistent_term.get(@key, %{})
    now = System.monotonic_time(:second)

    if now - Map.get(fetched, key, now - @fetch_seconds) >= @fetch_seconds do
      :persistent_term.put(@key, Map.put(fetched, key, now))
      # Without an answer of the server, Koba uses what the clone knows.
      Commands.fetch(folder, ref)
    end

    :ok
  end
end
