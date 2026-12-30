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
