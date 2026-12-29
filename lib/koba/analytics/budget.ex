defmodule Koba.Analytics.Budget do
  @moduledoc """
  The cost of a repair, its budget, and what the repairs gave (#145).

  A repair is the one draft that `Koba.Analytics.Repairs` makes for a measured delay. When the draft is a
  ticket, the runs of that ticket are the cost of the repair. A repair stops when its budget is used, and
  when the same cause comes again after the correction. The functions `state/2`, `stop?/1`, `finish/2`,
  and `summary/1` read nothing and change nothing.

  `config :koba, :repair_budget_dollars` has the budget of one repair in dollars. Without it, there are 10.
  The value 0 means no limit.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Planner.{Item, Plan}
  alias Koba.Repo
  alias Koba.Work.{Attempt, Question, Run}

  @default 10.0

  @doc "The budget of one repair in millionths of a dollar, or nil for no limit."
  def limit do
    case Application.get_env(:koba, :repair_budget_dollars, @default) do
      dollars when is_number(dollars) and dollars > 0 -> round(dollars * 1_000_000)
      _ -> nil
    end
  end

  @doc "`:unknown` without a cost, `:used` when the cost is at the limit or above, and `:open`."
  def state(nil, _limit), do: :unknown
  def state(_spent, nil), do: :open
  def state(spent, limit) when spent >= limit, do: :used
  def state(_spent, _limit), do: :open

  @doc "If the work on this repair must stop: its budget is used, or its cause came again."
  def stop?(%{status: "repeated"}), do: true
  def stop?(%{status: "open", budget: :used}), do: true
  def stop?(_repair), do: false

  @doc "Why the work on a repair stopped, as a text for the page, or nil."
  def stop_text(%{status: "repeated"}),
    do: "Stopped: the same cause came again after the correction."

  def stop_text(%{status: "open", budget: :used} = repair),
    do: "Stopped: the budget of #{dollars(repair[:limit_micros])} is used."

  def stop_text(_repair), do: nil

  @doc "Millionths of a dollar as a text, for example `$1.25`."
  def dollars(nil), do: "unknown"

  def dollars(micros),
    do: "$" <> :erlang.float_to_binary(micros / 1_000_000, decimals: 2)

  @doc """
  The result of one repair try. A missing result never counts as a pass. `plan` has `budget_micros`, and
  `receipt` has `cost_micros`, `reproduced`, `passed`, and `improved`.
  """
  def finish(%{budget_micros: budget} = plan, receipt) do
    cost = receipt[:cost_micros]

    reason =
      cond do
        not is_integer(cost) or cost < 0 -> :cost_unknown
        is_integer(budget) and cost > budget -> :budget
        receipt[:reproduced] != true or receipt[:passed] != true -> :proof
        receipt[:improved] != true -> :repeated_cause
        true -> nil
      end

    Map.merge(plan, %{
      status: if(reason, do: :stopped, else: :accepted),
      reason: reason,
      cost_micros: cost
    })
  end

  @doc """
  What the accepted changes gave. Each row has `accepted`, `decisions`, `before_ms`, and `after_ms`. A value
  is nil when one accepted row does not have the number, because a part of the rows is not the result.
  """
  def summary(rows) do
    accepted = Enum.filter(rows, &(&1[:accepted] == true))
    count = length(accepted)
    recovered = Enum.count(accepted, &(&1[:decisions] == 0))
    decisions = Enum.map(accepted, & &1[:decisions])
    complete = Enum.all?(decisions, &(is_integer(&1) and &1 >= 0))

    savings =
      for row <- accepted,
          is_number(row[:before_ms]) and is_number(row[:after_ms]),
          do: row.before_ms - row.after_ms

    %{
      accepted: count,
      recovered: recovered,
      samples: length(rows),
      decisions_per_change: if(count > 0 and complete, do: Enum.sum(decisions) / count),
      unattended_rate: if(count > 0 and complete, do: recovered / count),
      saved_ms: if(count > 0 and length(savings) == count, do: Enum.sum(savings))
    }
  end

  @doc """
  The summary of the repairs of a sample: the time that each next step saves, how many corrections needed no
  decision of a person, and the decisions for each accepted change. A resolved repair is an accepted change.
  """
  def outcomes(repairs) when is_list(repairs) do
    repairs
    |> Enum.map(fn repair ->
      %{
        accepted: repair.status == "resolved",
        decisions: repair[:decisions],
        before_ms: seconds(repair.observed_seconds),
        after_ms: seconds(repair[:control_seconds])
      }
    end)
    |> summary()
  end

  def outcomes(_unavailable), do: nil

  defp seconds(number) when is_number(number), do: number * 1000
  defp seconds(_other), do: nil

  @doc """
  Adds the cost, the decisions, and the state of the budget to each repair, and stops the active run of a
  repair that must stop. An error leaves the repairs as they are, because a sample must not fail for this.
  """
  def account(repairs) when is_list(repairs) do
    limit = limit()
    repairs = Enum.map(repairs, &with_cost(&1, limit))
    Enum.each(repairs, &stop/1)
    repairs
  rescue
    _ -> repairs
  end

  def account(unavailable), do: unavailable

  defp with_cost(repair, limit) do
    {spent, decisions} =
      case ticket(repair[:item_id]) do
        nil -> {nil, nil}
        {repository, number} -> {spent(repository, number), decisions(repository, number)}
      end

    Map.merge(repair, %{
      cost_micros: spent,
      limit_micros: limit,
      decisions: decisions,
      budget: state(spent, limit)
    })
  end

  # The ticket that the draft of a repair became, or nil when it is still a draft.
  defp ticket(id) when is_integer(id) do
    query =
      from i in Item,
        join: p in Plan,
        on: p.id == i.plan_id,
        where: i.id == ^id and not is_nil(i.number),
        select: {p.repository, i.number}

    Repo.one(query)
  end

  defp ticket(_none), do: nil

  defp spent(repository, number) do
    query =
      from a in Attempt,
        join: r in Run,
        on: a.run_id == r.id,
        where: r.repository == ^repository and r.number == ^number,
        select: sum(a.cost)

    round((Repo.one(query) || 0.0) * 1_000_000)
  end

  # A decision is a question that a person answered.
  defp decisions(repository, number) do
    query =
      from q in Question,
        where: q.repository == ^repository and q.number == ^number and q.closed_by == "answer",
        select: count(q.id)

    Repo.one(query)
  end

  defp stop(repair) do
    with true <- stop?(repair),
         {repository, number} <- ticket(repair[:item_id]),
         %Run{} = run <- active(repository, number) do
      Koba.Work.stop(run)
    end
  end

  defp active(repository, number) do
    query =
      from r in Run,
        where: r.repository == ^repository and r.number == ^number and is_nil(r.finished_at),
        order_by: [desc: r.started_at],
        limit: 1

    Repo.one(query)
  end
end
