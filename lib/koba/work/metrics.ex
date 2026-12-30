defmodule Koba.Work.Metrics do
  @moduledoc """
  How much the owner must act: the interruptions for each finished ticket, the failures that Koba ended
  without the owner, and the oldest wait. With them are the time that Koba needed for a page, and the cost of
  the attempts. Each number has the same number of the period before it, so a page can compare them. A
  number that Koba did not record is nil, and never 0. It only reads.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo
  alias Koba.RunsReview.Usage
  alias Koba.Work.{Attempt, PageTimes, Question, QueueLine, Run}

  @days 30
  @good ~w(done nothing_to_do not_needed)
  @bad ~w(failed returned base changes_needed)

  @doc "The numbers of the last 30 days, of the 30 days before them, and the oldest waits of now."
  def read(now \\ DateTime.utc_now(:second)) do
    from = DateTime.add(now, -@days, :day)
    before = DateTime.add(from, -@days, :day)

    %{
      days: @days,
      now: period(from, now),
      before: period(before, from),
      oldest: oldest(now)
    }
  end

  @doc """
  The numbers of the runs with steps that started in this time. A finished ticket has a good attempt of
  step 20. An interruption is a question for the owner, or a step that the owner did. A recovery is a
  failure that a later good attempt of the run ended. It is unattended when no question and no word
  of the owner came between them. `page` has the mean and the slowest time of a page in this time, and
  `cost` the dollars at API prices that the attempts of these runs recorded. Each is nil without a record.
  `use` and `use_each` have the text of `Koba.RunsReview.Usage.cost_text/1` for all tickets and for one
  finished ticket, because only an API key pays these dollars.
  """
  def period(from, to) do
    runs =
      Repo.all(
        from r in Run,
          where: r.mode == "steps" and r.started_at >= ^from and r.started_at < ^to,
          select: r.id
      )

    attempts =
      from(a in Attempt,
        where: a.run_id in ^runs and not a.old,
        order_by: [a.run_id, a.position],
        select:
          map(
            a,
            ~w(run_id position step kind state cost payment tokens_in tokens_out started_at finished_at)a
          )
      )
      |> Repo.all()
      |> Enum.group_by(& &1.run_id)

    questions =
      from(q in Question, where: q.run_id in ^runs, select: {q.run_id, q.asked_at})
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    finished =
      for {id, list} <- attempts, Enum.any?(list, &(&1.step == 20 and &1.state in @good)), do: id

    interruptions =
      for id <- finished, reduce: 0 do
        sum -> sum + length(questions[id] || []) + Enum.count(attempts[id], &(&1.kind == "owner"))
      end

    recoveries =
      for {id, list} <- attempts, recovery <- recoveries(list, questions[id] || []), do: recovery

    %{
      runs: length(runs),
      finished: length(finished),
      interruptions: interruptions,
      interruptions_per_finished:
        if(finished == [], do: nil, else: Float.round(interruptions / length(finished), 2)),
      recoveries: length(recoveries),
      unattended_recoveries: Enum.count(recoveries, & &1),
      page: PageTimes.read(from, to),
      cost: cost(attempts)
    }
    |> Map.merge(used(attempts, length(finished)))
  end

  # An attempt without a cost has 0.0, so a sum of 0 is no record of a cost.
  defp cost(attempts) do
    sum =
      for {_id, list} <- attempts,
          attempt <- list,
          reduce: 0.0,
          do: (sum -> sum + (attempt.cost || 0.0))

    if sum > 0, do: Float.round(sum, 2)
  end

  # An attempt without a cost and without tokens is no record of a use.
  defp used(attempts, finished) do
    parts = attempts |> Map.values() |> Enum.concat() |> Usage.parts()
    used? = Enum.any?(parts, fn {_, cost, tokens} -> (cost || 0) > 0 or tokens > 0 end)

    %{
      use: if(used?, do: Usage.cost_text(parts)),
      use_each: if(used? and finished > 0, do: parts |> Usage.each(finished) |> Usage.cost_text())
    }
  end

  # For each end of a row of failures of one step: true when Koba ended it without the owner.
  defp recoveries(attempts, asked) do
    attempts
    |> Enum.chunk_while(
      nil,
      fn
        %{state: state} = attempt, nil when state in @bad ->
          {:cont, attempt}

        %{state: state, kind: kind} = attempt, %{} = first
        when state in @good and kind != "fix" ->
          {:cont, {first, attempt}, nil}

        _attempt, first ->
          {:cont, first}
      end,
      fn _open -> {:cont, nil} end
    )
    |> Enum.map(fn {first, last} ->
      between =
        Enum.filter(attempts, &(&1.position > first.position and &1.position <= last.position))

      Enum.all?(between, &(&1.kind != "owner")) and
        not Enum.any?(asked, &within?(&1, first.finished_at, last.finished_at || last.started_at))
    end)
  end

  defp within?(nil, _from, _to), do: false
  defp within?(_at, nil, _to), do: false
  defp within?(_at, _from, nil), do: false

  defp within?(at, from, to),
    do: DateTime.compare(at, from) != :lt and DateTime.compare(at, to) != :gt

  @doc """
  The oldest things that wait now, with their seconds: a question for the owner, a step that waits for a
  place, and a ticket in the queue. Nil when nothing of this kind waits.
  """
  def oldest(now \\ DateTime.utc_now(:second)) do
    question =
      Repo.one(
        from q in Question,
          join: r in Run,
          on: r.id == q.run_id,
          where: q.state == "open" and is_nil(r.finished_at),
          order_by: q.asked_at,
          limit: 1,
          select: %{repository: r.repository, number: r.number, since: q.asked_at}
      )

    step =
      Repo.one(
        from r in Run,
          where: is_nil(r.finished_at) and not is_nil(r.queued_at),
          order_by: r.queued_at,
          limit: 1,
          select: %{repository: r.repository, number: r.number, since: r.queued_at}
      )

    line =
      Repo.one(
        from l in QueueLine,
          where: is_nil(l.run_id) and is_nil(l.ended_at) and is_nil(l.done_at),
          order_by: l.added_at,
          limit: 1,
          select: %{repository: l.repository, number: l.number, since: l.added_at}
      )

    %{
      question: seconds(question, now),
      step: seconds(step, now),
      queue: seconds(line, now)
    }
  end

  defp seconds(nil, _now), do: nil
  defp seconds(%{since: nil}, _now), do: nil
  defp seconds(row, now), do: Map.put(row, :seconds, max(DateTime.diff(now, row.since), 0))

  @doc "A time in words, such as `3 h 20 min`."
  def time(nil), do: "none"
  def time(seconds) when seconds < 60, do: "#{seconds} s"
  def time(seconds) when seconds < 3_600, do: "#{div(seconds, 60)} min"

  def time(seconds) when seconds < 86_400,
    do: "#{div(seconds, 3_600)} h #{div(rem(seconds, 3_600), 60)} min"

  def time(seconds), do: "#{div(seconds, 86_400)} d #{div(rem(seconds, 86_400), 3_600)} h"
end
