defmodule Koba.Work.Media do
  @moduledoc """
  Read a pinned screenshot or recording on the execution host. Neither the URL nor
  the current worktree selects the file. Do not run filters or fetch missing blobs.
  """
  import Ecto.Query
  alias Koba.{Command, Repo, ServerMode, Workspace}
  alias Koba.Work.{Artifacts, Attempt, Run}

  @max 24 * 1024 * 1024
  @env [
    {"GIT_CONFIG_NOSYSTEM", "1"},
    {"GIT_CONFIG_GLOBAL", "/dev/null"},
    {"GIT_ALLOW_PROTOCOL", ""},
    {"GIT_TERMINAL_PROMPT", "0"},
    {"LC_ALL", "C"}
  ]
  @record ~r/\A100644 blob ([a-f0-9]{40}(?:[a-f0-9]{24})?) +([0-9]+)\t([^\0]+)\0\z/

  def read(repo, number, run, attempt, index) do
    with false <- ServerMode.on?(),
         {:ok, ^run} <- Ecto.UUID.cast(run),
         {:ok, ^attempt} <- Ecto.UUID.cast(attempt),
         true <- byte_size(index) in 1..4 and index =~ ~r/\A[0-9]+\z/,
         %{record: record, clone: clone} <- recorded(repo, number, run, attempt),
         {:ok, commit, file, mime} <- Artifacts.preview(record, String.to_integer(index)),
         dir when is_binary(dir) <- Workspace.clone(repo),
         true <- same_clone?(dir, clone),
         {"commit\n", 0} <- git(dir, ["cat-file", "-t", commit], 64),
         {info, 0} <- git(dir, ["ls-tree", "-lz", commit, "--", file], 1024),
         [_, oid, length, ^file] <- Regex.run(@record, info),
         size when size in 1..@max <- String.to_integer(length),
         {data, 0} when byte_size(data) == size <- git(dir, ["cat-file", "blob", oid], size),
         true <- valid?(mime, data) do
      {:ok, mime, data}
    else
      _ -> :error
    end
  rescue
    _ in [ArgumentError, ErlangError, File.Error] -> :error
  end

  defp recorded(repo, number, run, attempt) do
    Repo.one(
      from a in Attempt,
        join: r in Run,
        on: a.run_id == r.id,
        where:
          fragment("lower(?)", r.repository) == ^String.downcase(repo) and r.number == ^number and
            r.id == ^run and a.id == ^attempt,
        select: %{
          record: %{handoff: a.handoff, proof: fragment("? - 'output'::text", a.proof)},
          clone: r.clone
        }
    )
  end

  defp same_clone?(dir, clone) when is_binary(clone) do
    root = Application.fetch_env!(:koba, :workspace) |> Path.expand()
    relative = Path.relative_to(Path.expand(dir), root)

    Path.type(relative) == :relative and relative not in ["", "."] and
      ".." not in Path.split(relative) and Path.expand(clone, root) == Path.expand(dir) and
      Enum.reduce_while(Path.split(relative) ++ [".git"], root, fn part, parent ->
        path = Path.join(parent, part)

        case File.lstat(path) do
          {:ok, %{type: :directory}} -> {:cont, path}
          _ -> {:halt, false}
        end
      end) != false
  end

  defp same_clone?(_, _), do: false

  defp git(dir, args, limit) do
    Command.bytes(
      [
        "git",
        "--no-lazy-fetch",
        "--no-replace-objects",
        "--literal-pathspecs",
        "--git-dir",
        Path.join(dir, ".git") | args
      ],
      env: @env,
      longest: limit,
      timeout: 5
    )
  end

  defp valid?("image/png", <<137, "PNG", 13, 10, 26, 10, _::binary>>), do: true
  defp valid?("image/jpeg", <<255, 216, 255, _::binary>>), do: true
  defp valid?("image/webp", <<"RIFF", _::32, "WEBP", _::binary>>), do: true
  defp valid?("video/mp4", <<_::32, "ftyp", _::binary>>), do: true
  defp valid?("video/webm", <<0x1A, 0x45, 0xDF, 0xA3, _::binary>>), do: true
  defp valid?(_, _), do: false
end
