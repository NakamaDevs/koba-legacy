defmodule Koba.Upkeep.Proposal do
  @moduledoc """
  Compares the items of a board with the rules, and gives the changes. It uses no database, no network, and no
  clock. See `docs/specs/k44-keep-the-board-current.md`.

  A row is one change of one field. `before` and `after` are lists, and an empty list is an empty field. A row
  that nobody could decide has nil in `after`.
  """

  alias Koba.Upkeep.{Rules, Source}

  @doc """
  The rows, what GitHub does not have, and the numbers of the items that are not on the board. `left_out?` says if
  the owner left out a row. These rows are in `left_out`, and the next rule decides as if they were not there.
  """
  def new(source, rules, facts, now, left_out? \\ fn _row -> false end) do
    items = Enum.reject(source.items, &ignored?(&1, rules["ignore"]))

    {rows, left_out} =
      items
      |> Enum.map(fn item ->
        full = fn row ->
          %{item: item, mark: nil, needs: nil, sure: true} |> Map.merge(row) |> known(source)
        end

        rows(item, rules, facts[item["number"]], now, &Enum.split_with(&1, left_out?), full)
      end)
      |> Enum.unzip()

    %{
      rows: Enum.concat(rows),
      left_out: Enum.concat(left_out),
      missing: missing(source, rules),
      off_board:
        if(board?(rules),
          do: for(%{"board_item" => nil} = item <- items, do: item["number"]),
          else: []
        )
    }
  end

  defp ignored?(item, ignore) do
    item["number"] in ignore["numbers"] or
      Enum.any?(ignore["labels"], &Source.label?(item, &1)) or
      Enum.any?(ignore["authors"], &same_author?(&1, item["author"]))
  end

  @doc "GitHub gives the account of a program with or without `[bot]`."
  def same_author?(_name, nil), do: false
  def same_author?(one, two), do: Rules.same?(plain(one), plain(two))
  defp plain(name), do: String.replace(name, ~r/\[bot\]\z/i, "")

  defp board?(rules), do: Enum.any?(~w(status stale assignee), &rules[&1])

  # The order matters: a later rule sees the result of an earlier one. Gives the rows and the ones that are left out.
  defp rows(item, rules, facts, now, split, full) do
    all = if item["board_item"], do: statuses(item, rules, facts, now), else: []
    {out, good} = all |> Enum.map(full) |> split.()
    # The first rule that the owner did not leave out decides.
    status = Enum.take(good, 1)
    after_status = if status == [], do: Source.value(item, "status"), else: hd(status).after

    others =
      assignee(item, rules["assignee"], after_status, status != []) ++
        milestone(item, rules) ++ labels(item, rules)

    {others_out, others} = others |> Enum.map(full) |> split.()

    # The assignee that went out together with a status stays out for this status.
    {with_status, _} =
      out
      |> Enum.flat_map(&assignee(item, rules["assignee"], &1.after, true))
      |> Enum.map(full)
      |> split.()

    {status ++ others, out ++ others_out ++ with_status}
  end

  # Each change of the status that a rule gives, the most important one first.
  defp statuses(item, rules, facts, now) do
    wanted =
      for row <- wanted(item["status"], rules["status"], facts.state),
          do:
            Map.merge(
              %{key: "status", field: "status", before: Source.value(item, "status")},
              row
            )

    wanted ++ List.wrap(stale(item, rules["stale"], facts, now))
  end

  defp wanted(_status, nil, _state), do: []

  defp wanted(status, rule, state) do
    start = status || rule["missing"]

    work =
      for work <- rule["work"],
          work["when"] == state and start in work["from"] and work["to"] != start,
          do: %{
            after: [work["to"]],
            rule: "status.work",
            reason: state(state),
            mark: status && "replaces"
          }

    missing =
      if status == nil and start != nil,
        do: [%{after: [start], rule: "status.missing", reason: "It has no status"}],
        else: []

    work ++ missing
  end

  defp state("started"), do: "Git or a pull request shows open work"
  defp state("on_main"), do: "Its work is on the main branch"
  defp state("in_production"), do: "Its work is in production"

  # A new status is an activity, so an item with a row for its status is not stale.
  defp stale(_item, nil, _facts, _now), do: nil
  defp stale(_item, _rule, %{at: nil}, _now), do: nil

  defp stale(item, rule, facts, now) do
    if item["status"] in rule["from"] and item["status"] != rule["to"] and not facts.active? and
         DateTime.diff(now, facts.at) >= rule["days"] * 86_400 do
      %{
        key: "status",
        field: "status",
        before: [item["status"]],
        after: [rule["to"]],
        rule: "stale",
        mark: "replaces",
        reason:
          "No activity since #{Calendar.strftime(facts.at, "%Y-%m-%d")}. Koba writes no comment"
      }
    end
  end

  defp assignee(item, rule, [status], changes?) when rule != nil do
    before = Source.value(item, "assignee")

    if status in rule["remove_in"] and before != [],
      do: [
        %{
          key: "assignee",
          field: "assignee",
          before: before,
          after: [],
          rule: "assignee.remove_in",
          mark: "removes",
          needs: if(changes?, do: "status"),
          reason: "An item in #{status} has no assignee"
        }
      ],
      else: []
  end

  defp assignee(_item, _rule, _status, _changes?), do: []

  # Only an empty milestone gets one. A person can have a reason for a different one.
  defp milestone(%{"milestone" => nil} = item, %{"milestones" => [_ | _] = milestones} = rules) do
    found =
      for one <- milestones,
          label = Enum.find(one["labels"], &Source.label?(item, &1)),
          do: {one["name"], label}

    row = %{key: "milestone", field: "milestone", before: [], rule: "milestones"}

    case found do
      [{name, label}] ->
        [
          Map.merge(row, %{
            after: [name],
            reason: "The label #{label} leads only to this milestone"
          })
        ]

      _ ->
        why =
          if found == [],
            do: "No label leads to a milestone",
            else: "Its labels lead to #{Enum.map_join(found, " and ", &elem(&1, 0))}"

        values = Enum.map(milestones, &Map.take(&1, ~w(name about)))
        [open(row, item, why, values, rules)]
    end
  end

  defp milestone(_item, _rules), do: []

  defp labels(item, rules) do
    for {%{"one_of" => names}, index} <- Enum.with_index(rules["labels"], 1),
        not Enum.any?(names, &Source.label?(item, &1)) do
      row = %{key: "label:#{index}", field: "label", before: [], rule: "labels"}

      case names do
        [name] ->
          Map.merge(row, %{after: [name], sure: false, reason: "Each item needs this label"})

        _ ->
          why = "It has none of #{Enum.join(names, ", ")}"
          open(row, item, why, Enum.map(names, &%{"name" => &1, "about" => ""}), rules)
      end
    end
  end

  # `ask` has the values for the model. Without it, only the owner can decide.
  defp open(row, item, why, values, rules) do
    read? = Enum.any?(rules["text_from"], &same_author?(&1, item["author"]))

    Map.merge(row, %{
      after: nil,
      sure: false,
      reason:
        if(read?,
          do: why,
          else: "#{why}. Its author is not in text_from, so the model did not read it"
        ),
      ask: if(read?, do: values)
    })
  end

  @doc "Puts the answers of the model in their rows. An answer is `{:ok, value or nil, reason}` or `{:error, text}`."
  def answered(rows, answers, source) do
    for row <- rows do
      row =
        case answers[{row.item["id"], row.key}] do
          nil ->
            row

          {:ok, nil, reason} ->
            %{row | reason: "#{row.reason}. The model does not know: #{reason}"}

          {:ok, value, reason} ->
            %{row | after: [value], reason: "#{row.reason}. The model: #{reason}"}

          {:error, text} ->
            %{row | reason: "#{row.reason}. No answer of the model: #{text}"}
        end

      row |> Map.delete(:ask) |> known(source)
    end
  end

  # The name as GitHub writes it, and if it exists.
  defp known(%{after: [name]} = row, source) do
    found = Enum.find(options(source, row.field), &same_value?(row.field, &1, name))
    Map.merge(row, %{after: [found || name], possible: found != nil})
  end

  defp known(row, _source), do: Map.put(row, :possible, true)

  defp same_value?("label", one, two), do: Rules.same?(one, two)
  defp same_value?(_field, one, two), do: one == two

  @doc "The values of a field that GitHub has."
  def options(source, "milestone"), do: Enum.map(source.milestones, & &1["name"])
  def options(source, "label"), do: Enum.map(source.labels, & &1["name"])
  def options(%{board: nil}, "status"), do: []
  def options(source, "status"), do: Enum.map(source.board["options"], & &1["name"])
  def options(_source, "assignee"), do: []

  # Each name of the file that GitHub does not have.
  defp missing(source, rules) do
    milestones = Enum.map(rules["milestones"], & &1["name"])

    labels =
      Enum.flat_map(rules["milestones"], & &1["labels"]) ++
        Enum.flat_map(rules["labels"], & &1["one_of"]) ++ rules["ignore"]["labels"]

    status = rules["status"] || %{"missing" => nil, "work" => []}
    stale = rules["stale"] || %{"from" => []}

    statuses =
      [status["missing"], stale["to"] | stale["from"]] ++
        Enum.flat_map(status["work"], &[&1["to"] | &1["from"]]) ++
        ((rules["assignee"] || %{})["remove_in"] || [])

    for {field, names} <- [{"milestone", milestones}, {"label", labels}, {"status", statuses}],
        name <- Enum.uniq(names),
        name != nil,
        not Enum.any?(options(source, field), &same_value?(field, &1, name)),
        do: %{"field" => field, "name" => name}
  end

  @doc "If the owner finds this row selected: it is sure, it fills an empty field, and GitHub has the value."
  def selected?(row), do: row.sure and row.possible and row.mark == nil and row.after != nil

  @doc "How many open items have each milestone and each status. An empty text is no value."
  def counts(source) do
    for field <- ["milestone" | if(source.board, do: ["status"], else: [])], into: %{} do
      {field, Enum.frequencies_by(source.items, &(&1[field] || ""))}
    end
  end

  @doc "The counts after these rows, as `{name, now, after}`, with the empty value last."
  def counts(now, rows, field) do
    changed =
      for %{field: ^field, after: [_ | _] = new} = row <- rows, reduce: now[field] || %{} do
        counts ->
          counts
          |> Map.update(List.first(row.before) || "", 0, &(&1 - 1))
          |> Map.update(hd(new), 1, &(&1 + 1))
      end

    for {name, count} <- Enum.sort_by(changed, fn {name, _} -> {name == "", name} end),
        do: {name, (now[field] || %{})[name] || 0, count}
  end
end
