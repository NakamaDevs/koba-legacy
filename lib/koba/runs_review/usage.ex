defmodule Koba.RunsReview.Usage do
  @moduledoc """
  What pays for the sessions, and how much of the limits of the subscription is used. Koba reads no credential
  for this: it asks Claude Code. The report of Claude Code is experimental, so each field that is missing is
  "not known". A subscription has percentages, and never a price in dollars.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Repo}
  alias Koba.Work.Attempt

  @unknown "not known"
  @command ~w(claude -p /usage --output-format stream-json --verbose)

  @doc "Gives `payment`, `limits`, `extra_use`, and `read_at`, with texts as keys, so that a run can keep it."
  def read do
    events = report()
    source = key_source(events) || kept_source()

    events
    |> report_of()
    |> Map.merge(%{
      "payment" => payment(source),
      "read_at" => DateTime.to_iso8601(DateTime.utc_now(:second))
    })
  end

  @doc """
  The limits and the use above the plan from the events of the report. Claude Code gives the limits as a list
  in `rate_limits.limits`, and the use above the plan next to this list. The use above the plan is no limit.
  """
  def report_of(events) do
    usage = Enum.find_value(events, &find(&1, "usage_report")) || %{}
    rates = usage["rate_limits"]
    {extra, rates} = if is_map(rates), do: Map.pop(rates, "extra_usage"), else: {nil, rates}
    extra = if is_map(extra), do: extra, else: usage["extra_usage"]
    extra = if is_map(extra), do: extra["is_enabled"]

    %{
      "limits" =>
        limits(if(is_map(rates) and is_list(rates["limits"]), do: rates["limits"], else: rates)),
      "extra_use" => if(is_boolean(extra), do: extra, else: @unknown)
    }
  end

  @doc "A text for the page about what pays."
  def payment_text(%{"payment" => "subscription", "extra_use" => true}),
    do: "A subscription pays. Use above the plan costs money."

  def payment_text(%{"payment" => "subscription"}), do: "A subscription pays."

  def payment_text(%{"payment" => "API key"}),
    do: "An API key pays. Each session costs real dollars."

  def payment_text(_), do: "Koba does not know what pays for the sessions."

  @doc """
  A text for the page about what pays for the attempts of one step. It gets the payment of each attempt. An
  attempt whose session did not say it is "not known": Koba does not take the payment of another session.
  """
  def pays_text(payments) do
    case Enum.uniq(payments) do
      ["subscription"] -> "a subscription pays"
      ["API key"] -> "an API key pays"
      kinds -> if "API key" in kinds, do: "an API key pays a part", else: "what pays: #{@unknown}"
    end
  end

  @doc """
  The one text for the use of sessions, for each page, the API and the command. It gets a list of
  `{payment, dollars at API prices, tokens}`. A subscription shows tokens and never money. An API key shows its
  dollars. A part without a record of its payment gets the payment of the account when a subscription pays
  for the account (`account/0`), so the price of the API is never money there. When Koba does not know what
  pays, it shows the price of the API and says so.
  """
  def cost_text(parts, account \\ nil)
  def cost_text([], _account), do: "no model"

  def cost_text(parts, account) do
    sums =
      parts
      |> with_account(account)
      |> Enum.reduce(%{}, fn {payment, cost, tokens}, sums ->
        Map.update(sums, payment, {cost || 0.0, tokens || 0}, fn {costs, all} ->
          {costs + (cost || 0.0), all + (tokens || 0)}
        end)
      end)

    for(kind <- ["subscription", "API key", @unknown], sum = sums[kind], do: one(kind, sum))
    |> Enum.join(" + ")
  end

  @doc """
  The real dollars that an API key pays in the parts of `cost_text/1`, or nil when no API key pays. A number
  for a program has no words, so the price of the API of a subscription is never in it.
  """
  def dollars(parts, account \\ nil) do
    paid = for {"API key", cost, _tokens} <- with_account(parts, account), do: (cost || 0.0) * 1.0
    if paid != [], do: Float.round(Enum.sum(paid), 2)
  end

  # Koba asks for the payment of the account only when a part has no record.
  defp with_account(parts, account) do
    parts =
      for {payment, cost, tokens} <- parts do
        {if(payment in ["subscription", "API key"], do: payment, else: @unknown), cost, tokens}
      end

    if Enum.any?(parts, &(elem(&1, 0) == @unknown)) and (account || account()) == "subscription",
      do: for({payment, cost, tokens} <- parts, do: {known(payment), cost, tokens}),
      else: parts
  end

  defp known(@unknown), do: "subscription"
  defp known(payment), do: payment

  @doc "The parts of `cost_text/1` for one of `count` equal pieces, for example for one finished ticket."
  def each(parts, count) when count > 0 do
    for {payment, list} <- Enum.group_by(parts, &elem(&1, 0)) do
      cost = list |> Enum.map(&(elem(&1, 1) || 0.0)) |> Enum.sum()
      tokens = list |> Enum.map(&(elem(&1, 2) || 0)) |> Enum.sum()
      {payment, cost / count, div(tokens, count)}
    end
  end

  defp one("subscription", {_cost, 0}), do: "tokens #{@unknown}, a subscription pays"
  defp one("subscription", {_cost, tokens}), do: "#{tokens} tokens, a subscription pays"
  defp one("API key", {cost, _tokens}), do: "#{money(cost)}, an API key pays"
  defp one(_, {cost, 0}) when cost <= 0, do: "cost #{@unknown}, what pays: #{@unknown}"
  defp one(_, {cost, tokens}) when cost <= 0, do: "#{tokens} tokens, what pays: #{@unknown}"
  defp one(_, {cost, _tokens}), do: "#{money(cost)} at API prices, what pays: #{@unknown}"

  defp money(cost), do: "$" <> :erlang.float_to_binary(cost / 1, decimals: 2)

  @doc "What the tries of agents used, for `cost_text/1`. A program has no session."
  def parts(attempts) do
    for attempt <- attempts, attempt.kind in ~w(claude fix) do
      {Map.get(attempt, :payment), attempt.cost,
       (Map.get(attempt, :tokens_in) || 0) + (Map.get(attempt, :tokens_out) || 0)}
    end
  end

  @doc "The text of `cost_text/1` for one run of a ticket, or nil when no session worked in it."
  def run_text(run), do: run |> run_use() |> elem(0)

  @doc "The text of `run_text/1` and the dollars of `dollars/1` for one run of a ticket."
  def run_use(run) do
    attempts =
      Repo.all(
        from a in Attempt,
          where: a.run_id == ^run.id and a.kind in ["claude", "fix"],
          select: map(a, [:kind, :payment, :cost, :tokens_in, :tokens_out])
      )

    parts =
      cond do
        attempts != [] -> parts(attempts)
        # A run of one session has no attempt, so its payment has no record.
        (run.cost || 0) > 0 -> [{nil, run.cost, nil}]
        true -> nil
      end

    if parts, do: {cost_text(parts), dollars(parts)}, else: {nil, nil}
  end

  @doc """
  What pays for the account, from the last look of the review of the runs. Only a number for all sessions
  together uses it, because such a number has no record for each session.
  """
  def account do
    case Koba.Tasks.Program.last_result("review-runs") do
      %{result: %{"usage" => %{"payment" => payment}}} -> payment
      _ -> @unknown
    end
  rescue
    _ -> @unknown
  end

  def payment("none"), do: "subscription"
  def payment(source) when is_binary(source) and source != "", do: "API key"
  def payment(_), do: @unknown

  # The report uses no model. An older Claude Code that does not know the options gives nothing.
  defp report do
    with {help, 0} <- Command.run(~w(claude --help), timeout: 20),
         true <- help =~ "--output-format" and help =~ "--verbose",
         {output, 0} <- Command.run(@command, timeout: 60) do
      for line <- String.split(output, "\n", trim: true),
          String.starts_with?(line, "{"),
          {:ok, %{} = event} <- [Jason.decode(line)],
          do: event
    else
      _ -> []
    end
  end

  defp key_source(events),
    do: Enum.find_value(events, &(is_binary(&1["apiKeySource"]) && &1["apiKeySource"]))

  # The first event of a session says it, when Koba kept this event.
  defp kept_source do
    Repo.all(from a in Attempt, order_by: [desc: a.started_at], limit: 20, select: a.events)
    |> Enum.concat()
    |> Enum.find_value(&(is_map(&1) && find(&1, "apiKeySource")))
  rescue
    _ -> nil
  end

  defp find(%{} = map, key) do
    case map do
      %{^key => value} when value != nil -> value
      _ -> Enum.find_value(Map.values(map), &find(&1, key))
    end
  end

  defp find(list, key) when is_list(list), do: Enum.find_value(list, &find(&1, key))
  defp find(_other, _key), do: nil

  defp limits(%{} = limits) do
    for {name, %{} = limit} <- limits, do: limit(Map.put_new(limit, "name", name))
  end

  defp limits(limits) when is_list(limits), do: for(%{} = limit <- limits, do: limit(limit))
  defp limits(_), do: []

  defp limit(limit) do
    percent = first(limit, ~w(used_percentage percent_used used_percent utilization percent))

    %{
      "name" => name(limit),
      "percent" => if(is_number(percent), do: percent(percent), else: @unknown),
      "resets_at" => to_string(first(limit, ~w(resets_at reset_at resets)) || @unknown)
    }
  end

  # A limit for one model has the name of the model.
  defp name(limit) do
    name = to_string(first(limit, ~w(name kind type window)) || @unknown)

    case get_in(limit, ["scope", "model", "display_name"]) do
      "" <> model -> "#{name} (#{model})"
      _ -> name
    end
  rescue
    _ -> @unknown
  end

  # Some reports give a part of 1, and others a percentage.
  defp percent(number) when is_float(number) and number <= 1.0, do: round(number * 100)
  defp percent(number), do: round(number)

  defp first(map, keys), do: Enum.find_value(keys, &map[&1])
end
