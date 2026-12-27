defmodule Koba.Connector.Git do
  @moduledoc """
  The reads of Git for the connector. The settings of a clone can name programs, and none of them starts
  here. See decision 28 of `docs/specs/k34-many-computers.md`.

  Each command has a time limit in milliseconds. Without a good answer of Git, a value is nil: the
  computer never says "no changes" when it does not know.
  """

  alias Koba.Command
  alias Koba.Workspace.Local

  # Git writes these letters, a space, and the name of the file.
  @change ~r/\A[ MTADRCU?]{2} /
  # `Koba.Command` cuts the start of a long output, and then the number would be wrong.
  @longest 50_000_000

  @doc "The clone, and then its worktrees, or nil."
  def worktrees(directory, limit) do
    with {:ok, text} <- run(directory, ~w(worktree list --porcelain), limit),
         [_ | _] = worktrees <- Local.worktrees_of(text),
         do: worktrees,
         else: (_ -> nil)
  end

  @doc "The repository on GitHub, or nil."
  def repository(directory, limit) do
    with {:ok, text} <- run(directory, ~w(config --get remote.origin.url), limit),
         do: Local.repository(text)
  end

  @doc "The number of changed files, or nil."
  def changes(directory, limit) do
    # Git starts a second Git in a submodule, and that one does not get these settings.
    status = ~w(status --porcelain --ignore-submodules=dirty)

    with {:ok, settings} <- without_programs(directory, limit),
         {:ok, text} <- run(directory, status, limit, settings),
         lines = String.split(text, "\n", trim: true),
         # Another line is a warning, for example about a folder that Git cannot read.
         true <- Enum.all?(lines, &(&1 =~ @change)) do
      length(lines)
    else
      _ -> nil
    end
  end

  @doc "The time of the last commit, or nil. `revisions` is for example `--branches`."
  def last_commit_at(directory, revisions, limit) do
    # With `log.showSignature`, Git would start the program for signatures.
    log = ["log", "-1", "--no-show-signature", "--format=%cI" | revisions]

    with {:ok, text} <- run(directory, log, limit) do
      text
      |> String.split("\n", trim: true)
      |> Enum.find(&match?({:ok, _time, _offset}, DateTime.from_iso8601(&1)))
    end
  end

  # An empty program is no program. A clone can give its filters any name.
  defp without_programs(directory, limit) do
    case git(directory, ~w(config -z --name-only --get-regexp ^filter\\.), limit) do
      {text, status} when status in [0, 1] ->
        names =
          for key <- String.split(text, "\0", trim: true),
              [_, name] <- [Regex.run(~r/\Afilter\.(.+)\.[^.]+\z/s, key)],
              uniq: true,
              do: name

        filters =
          for name <- names,
              {key, value} <- [{"clean", ""}, {"process", ""}, {"required", "false"}],
              do: {"filter.#{name}.#{key}", value}

        {:ok, [{"core.fsmonitor", "false"} | filters]}

      _ ->
        nil
    end
  end

  defp run(directory, arguments, limit, settings \\ []) do
    case git(directory, arguments, limit, settings) do
      {text, 0} -> {:ok, text}
      _ -> nil
    end
  end

  defp git(directory, arguments, limit, settings \\ []) do
    # Variables, because an option `-c` cannot have a name with `=`. The program `env` sets them, because
    # a port of Erlang removes a variable with an empty value.
    settings =
      for {{key, value}, index} <- Enum.with_index(settings),
          pair <- ["GIT_CONFIG_KEY_#{index}=#{key}", "GIT_CONFIG_VALUE_#{index}=#{value}"],
          do: pair

    variables = [
      "GIT_CONFIG_COUNT=#{div(length(settings), 2)}",
      # With a broken clone, Git would look for another one in the folders above it.
      "GIT_CEILING_DIRECTORIES=#{Path.dirname(directory)}",
      # A clone without all files would get them from its server.
      "GIT_NO_LAZY_FETCH=1"
    ]

    git = ["git", "--no-optional-locks", "-C", directory | arguments]

    Command.run(["env" | variables ++ settings] ++ git,
      timeout: limit / 1000,
      longest: @longest
    )
  end
end
