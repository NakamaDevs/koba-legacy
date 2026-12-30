defmodule Koba.RunsReview.Groups do
  @moduledoc """
  Finds what repeats in the attempts of the runs, without a model. It gets rows with the attempt and its run, in
  the order of the run and of the position, and it gives the groups as maps.
  """

  alias Koba.Tasks.Checks

  # In characters.
  @text 600
  # Seconds without a change after which a run that did not start is a finding.
  @quiet 15 * 60

  @doc """
  `rows` are maps with `:run`, `:repository`, `:number`, `:position`, `:step`, `:kind`, `:state`, `:message`,
  `:cost`, `:seconds`, and `:at`. `own` has `{repository, number}` of the tickets that the review made.
  """
  def find(rows, own \\ []) do
    rows = Enum.reject(rows, &({String.downcase(&1.repository), &1.number} in own))

    runs =
      rows
      |> Enum.group_by(& &1.run)
      |> Map.values()
      |> Enum.map(&Enum.sort_by(&1, fn r -> r.position end))

    (failures(rows) ++ corrections(runs) ++ returns(runs))
    |> Enum.sort_by(&(-&1.seconds))
  end

  @doc """
  The runs that did not start and did not change for 15 minutes, as groups. `runs` are maps with `:repository`,
  `:number`, `:step`, `:state`, `:message`, `:changed_at`, `:queued_at`, `:held`, and `:pause`. A run that is in
  the queue or in a pause waits for a known reason, so it is no finding. A run that waits did no work, so its
  group has no seconds of work and no cost.
  """
  def waiting(runs, now, own \\ []) do
    runs
    |> Enum.filter(fn run ->
      run.state == "starting" and run.queued_at == nil and run.held == nil and run.pause == nil and
        DateTime.diff(now, run.changed_at) >= @quiet and
        {String.downcase(run.repository), run.number} not in own
    end)
    |> Enum.group_by(&{String.downcase(&1.repository), sign(&1.message)})
    |> Enum.map(fn {{_, sign}, found} ->
      rows =
        for run <- found do
          %{
            repository: run.repository,
            number: run.number,
            at: run.changed_at,
            seconds: 0,
            cost: 0.0,
            tokens: 0,
            message: "Ticket #{run.number} does not start since #{run.changed_at}. #{run.message}"
          }
        end

      step = found |> Enum.map(& &1.step) |> Enum.reject(&is_nil/1) |> Enum.min(fn -> nil end)

      "waiting"
      |> group(rows, step, sign, "Runs do not start: #{String.slice(sign, 0, 70)}")
      |> Map.put(:key, key(["waiting", String.downcase(hd(found).repository), sign]))
    end)
  end

  # The same failure of a program in more than one attempt or ticket.
  defp failures(rows) do
    rows
    |> Enum.filter(&(&1.kind == "program" and &1.state == "failed"))
    |> Enum.group_by(&{String.downcase(&1.repository), &1.step, sign(&1.message)})
    |> Enum.filter(fn {_, found} -> length(found) > 1 end)
    |> Enum.map(fn {{_, step, sign}, found} ->
      group(
        "failure",
        found,
        step,
        sign,
        "Step #{step} fails again and again: #{String.slice(sign, 0, 70)}"
      )
    end)
  end

  # A correction that said that it could not help, or after which the program failed again.
  defp corrections(runs) do
    runs
    |> Enum.flat_map(fn run ->
      run
      |> Enum.chunk_every(2, 1)
      |> Enum.filter(fn
        [%{kind: "fix", state: "failed"} | _] -> true
        [%{kind: "fix", step: step}, %{kind: "program", state: "failed", step: step}] -> true
        _ -> false
      end)
      |> Enum.map(&hd/1)
    end)
    |> Enum.group_by(&{String.downcase(&1.repository), &1.step})
    |> Enum.filter(fn {_, found} -> length(found) > 1 end)
    |> Enum.map(fn {{_, step}, found} ->
      group("correction", found, step, "", "The corrections of step #{step} do not help")
    end)
  end

  # A step that goes back to an earlier one in most of the tickets that get there.
  defp returns(runs) do
    back =
      for run <- runs, [from, to] <- Enum.chunk_every(run, 2, 1, :discard), to.step < from.step do
        {from, to}
      end

    back
    |> Enum.group_by(fn {from, to} -> {String.downcase(from.repository), from.step, to.step} end)
    |> Enum.filter(fn {{repository, from, _to}, found} ->
      tickets = found |> Enum.map(fn {row, _} -> row.run end) |> Enum.uniq() |> length()

      reached =
        Enum.count(runs, fn run ->
          String.downcase(hd(run).repository) == repository and Enum.any?(run, &(&1.step == from))
        end)

      tickets > 1 and tickets * 2 >= reached
    end)
    |> Enum.map(fn {{_, from, to}, found} ->
      # The time of a return is the work that runs again after it.
      again = Enum.map(found, &elem(&1, 1))

      "return"
      |> group(
        Enum.map(found, &elem(&1, 0)),
        from,
        "to #{to}",
        "Step #{from} returns to step #{to} in most tickets"
      )
      |> Map.update!(:seconds, &(&1 + (again |> Enum.map(fn r -> r.seconds end) |> Enum.sum())))
    end)
  end

  defp group(kind, found, step, sign, title) do
    first = hd(found)
    repository = first.repository
    times = Enum.map(found, & &1.at)

    %{
      key: key([kind, String.downcase(repository), step, sign]),
      kind: kind,
      repository: repository,
      step: step,
      title: title,
      count: length(found),
      tickets: found |> Enum.map(& &1.number) |> Enum.uniq() |> Enum.sort(),
      seconds: found |> Enum.map(& &1.seconds) |> Enum.sum(),
      cost: found |> Enum.map(& &1.cost) |> Enum.sum() |> Float.round(2),
      tokens: found |> Enum.map(& &1.tokens) |> Enum.sum(),
      texts:
        found
        |> Enum.map(&text(&1.message))
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()
        |> Enum.take(3),
      first_at: Enum.min(times, DateTime),
      last_at: Enum.max(times, DateTime)
    }
  end

  @doc "The words of a message that are the same each time: without numbers, IDs, and paths."
  def sign(message) do
    message
    |> text()
    |> String.split("\n", trim: true)
    |> List.first("")
    |> String.replace(~r|(/[\w.-]+){2,}|, "<path>")
    |> String.replace(~r/[0-9a-f]{7,}|\d+/, "N")
    |> String.slice(0, 120)
  end

  defp text(message), do: message |> to_string() |> Checks.clean() |> String.slice(0, @text)

  defp key(parts) do
    hash = :crypto.hash(:sha256, Enum.map_join(parts, <<0>>, &to_string/1))
    hash |> Base.encode16(case: :lower) |> binary_part(0, 16)
  end
end
