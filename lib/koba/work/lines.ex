defmodule Koba.Work.Lines do
  @moduledoc """
  The lines that a ticket added and removed, in three groups: code, tests, and other files. `gate.pl` counts
  the lines of each file for a review and before each action. This module makes the sum of a ticket from
  these counts, and it reads and writes nothing. See `docs/specs/k88-look-for-what-can-go.md`.
  """

  @groups [:code, :tests, :other]
  # A growth is large with more lines than this, in the code or in the tests.
  @large 500
  @acts [12, 16, 17]
  @good ~w(done nothing_to_do changes_needed)

  @other_folders ~w(docs doc evidence)
  @other_names ~r/\.(?:md|markdown|txt|rst|json|lock|png|jpe?g|gif|svg|webp|ico|pdf|mp4|webm)\z|(?:\A|\/)(?:package-lock\.json|yarn\.lock|pnpm-lock\.yaml|LICENSE|CHANGELOG)\z/i
  @test_folders ~w(test tests spec specs __tests__ e2e)
  @test_names ~r/(?:_test\.\w+|(?:\A|\/)test_[^\/]+\.py|\.(?:test|spec)\.\w+)\z/

  def groups, do: @groups
  def large, do: @large

  @doc "The group of a file, from its path. The first rule that fits decides."
  def group(path) do
    folders = path |> Path.split() |> Enum.drop(-1)

    cond do
      Enum.any?(folders, &(&1 in @other_folders)) or path =~ @other_names -> :other
      Enum.any?(folders, &(&1 in @test_folders)) or path =~ @test_names -> :tests
      true -> :code
    end
  end

  @doc """
  The sum of a ticket: `%{code: %{added: 0, removed: 0}, tests: ..., other: ...}`, or nil when no attempt has
  a count. Each change counts one time: what each push, release, and deployment took, and then what the
  newest checks or the newest review saw after them. A file with the same digest as in an earlier count does
  not count again. An attempt that the owner set aside still counts when it pushed.
  """
  def of(attempts) do
    acted =
      for %{step: step, kind: "program", state: state, proof: %{"lines" => %{}} = proof} <-
            attempts,
          step in @acts and state in @good,
          do: proof

    seen =
      attempts
      |> Enum.reject(& &1.old)
      |> Enum.filter(&match?(%{"review" => %{"lines" => %{}}}, &1.proof))
      |> List.last()

    # The count of a review is only new when no action came after it.
    later =
      if seen && acted_after(attempts, seen) == 0,
        do: [
          %{"lines" => seen.proof["review"]["lines"], "files" => seen.proof["review"]["files"]}
        ],
        else: []

    if acted == [] and later == [], do: nil, else: sum(acted ++ later)
  end

  defp acted_after(attempts, seen) do
    Enum.count(
      attempts,
      &(&1.position > seen.position and &1.step in @acts and &1.kind == "program" and
          &1.state in @good)
    )
  end

  defp sum(counts) do
    empty = Map.new(@groups, &{&1, %{added: 0, removed: 0}})

    {total, _} =
      Enum.reduce(counts, {empty, MapSet.new()}, fn count, {total, seen} ->
        digests = count["files"] || %{}

        Enum.reduce(count["lines"], {total, seen}, fn {file, lines}, {total, seen} ->
          key = {file, digests[file]}

          case lines do
            [added, removed] when is_integer(added) and is_integer(removed) ->
              if digests[file] != nil and MapSet.member?(seen, key),
                do: {total, seen},
                else: {add(total, group(file), added, removed), MapSet.put(seen, key)}

            _ ->
              {total, seen}
          end
        end)
      end)

    total
  end

  defp add(total, group, added, removed) do
    Map.update!(total, group, &%{added: &1.added + added, removed: &1.removed + removed})
  end

  @doc "The groups with a large growth: more added lines than removed lines, by more than the limit."
  def large(nil), do: []

  def large(sum) do
    for group <- [:code, :tests], growth(sum[group]) > @large, do: group
  end

  def growth(%{added: added, removed: removed}), do: added - removed

  @doc "What the newest checks or the newest review counted for the change as it is now, or nil."
  def now(attempts) do
    attempts
    |> Enum.reject(& &1.old)
    |> Enum.filter(&match?(%{"review" => %{"lines" => %{}}}, &1.proof))
    |> List.last()
    |> case do
      nil -> nil
      seen -> sum([%{"lines" => seen.proof["review"]["lines"], "files" => %{}}])
    end
  end

  @doc "The reason of a large growth that the newest review gave, or nil."
  def reason(attempts) do
    attempts
    |> Enum.filter(&(&1.step == 10 and is_map(&1.handoff) and is_binary(&1.handoff["growth"])))
    |> List.last()
    |> case do
      nil -> nil
      review -> review.handoff["growth"]
    end
  end

  @doc "One line for a message or a page, for example `code +120 -30, tests +80 -0, other +10 -2`."
  def text(nil), do: "Not counted"

  def text(sum) do
    Enum.map_join(@groups, ", ", fn group ->
      "#{group} +#{sum[group].added} -#{sum[group].removed}"
    end)
  end
end
