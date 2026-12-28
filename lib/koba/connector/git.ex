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
    with {:ok, text} <- run(directory, ~w(worktree list --porcelain -z), limit),
         [_ | _] = worktrees <- Local.worktrees_of(text, "\0"),
         do: worktrees,
         else: (_ -> nil)
  end

  @doc "The branch of a worktree, or nil when it has none and without a good answer."
  def branch(directory, limit) do
    with {:ok, branch} <- run(directory, ~w(symbolic-ref -q HEAD), limit),
         do: branch |> String.trim_trailing("\n") |> String.replace_prefix("refs/heads/", "")
  end

  @doc "The repository on GitHub, or nil."
  def repository(directory, limit) do
    with {:ok, text} <- run(directory, ~w(config --get remote.origin.url), limit),
         do: Local.repository(text)
  end

  @doc """
  The number of changed files, or nil. `core.worktree` can name another work folder, and Git reads it
  only when `permitted?` says yes to its real path.
  """
  def changes(directory, permitted?, limit) do
    # Git starts a second Git in a submodule, and that one does not get these settings.
    status = ~w(status --porcelain --ignore-submodules=dirty)

    with {:ok, folder} <- run(directory, ~w(rev-parse --show-toplevel), limit),
         true <- permitted?.(String.replace_suffix(folder, "\n", "")),
         {:ok, settings} <- without_programs(directory, limit),
         {:ok, text} <- run(directory, status, limit, settings),
         lines = String.split(text, "\n", trim: true),
         # Another line is a warning, for example about a folder that Git cannot read.
         true <- Enum.all?(lines, &(&1 =~ @change)) do
      length(lines)
    else
      _ -> nil
    end
  end

  @doc """
  The time of the last commit of `HEAD` and of `branches`, which is `["--branches"]` or empty. It is
  `"none"` only when Git says that there is no commit, and nil without a good answer.
  """
  def last_commit_at(directory, branches, limit) do
    with nil <- log(directory, branches ++ ["HEAD"], limit),
         true <- no_commit?(directory, limit) do
      # Without a commit in its branch, `HEAD` is an error for Git, and other branches can have one.
      if branches == [], do: "none", else: log(directory, branches, limit)
    else
      false -> nil
      time -> time
    end
  end

  defp log(directory, revisions, limit) do
    # With `log.showSignature`, Git would start the program for signatures.
    log = ["log", "-1", "--no-show-signature", "--format=%cI" | revisions]

    case run(directory, log, limit) do
      {:ok, ""} ->
        "none"

      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.find(&match?({:ok, _time, _offset}, DateTime.from_iso8601(&1)))

      nil ->
        nil
    end
  end

  # If `HEAD` names a branch that does not exist. The status 2 says exactly this. A broken branch, or a
  # Git before 2.43, gives another one.
  defp no_commit?(directory, limit) do
    with {:ok, branch} <- run(directory, ~w(symbolic-ref -q HEAD), limit) do
      match?({_, 2}, git(directory, ["show-ref", "--exists", String.trim(branch)], limit))
    else
      nil -> false
    end
  end

  # An empty program is no program. A clone can give its filters any name, also an empty one.
  defp without_programs(directory, limit) do
    with {text, status} when status in [0, 1] <-
           git(directory, ~w(config -z --name-only --get-regexp ^filter\\.), limit),
         keys = String.split(text, "\0", trim: true),
         true <- Enum.all?(keys, &repeatable?/1) do
      names =
        for key <- keys,
            [_, name] <- [Regex.run(~r/\Afilter\.(.*)\.[^.]+\z/s, key)],
            uniq: true,
            do: name

      filters =
        for name <- names,
            {key, value} <- [{"clean", ""}, {"process", ""}, {"required", "false"}],
            do: {"filter.#{name}.#{key}", value}

      {:ok, [{"core.fsmonitor", "false"} | filters]}
    else
      _ -> nil
    end
  end

  # `Koba.Command` puts this character in place of bytes that are not UTF-8. The setting with the changed
  # name would not stop the filter. Another start is a warning of Git before the first name.
  defp repeatable?(key), do: String.starts_with?(key, "filter.") and not (key =~ "\uFFFD")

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
