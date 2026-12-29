defmodule Koba.Tickets.Criteria do
  @moduledoc """
  Makes the list of the criteria of a ticket from its text. A program makes this list, and not a model, so
  no words can make the scope of a run smaller. It reads and writes nothing. See
  `docs/specs/k90-one-true-state.md`.

  A criterion is a map with the texts `"id"` and `"text"`. The identifiers are T1, T2, and so on.
  """

  @most 40
  @heading ~r/^\s{0,3}(\#{1,6})\s+(.*?)\s*\#*\s*$/
  @bold ~r/^\s{0,3}(?:\*\*|__)([^*_]+?):?(?:\*\*|__):?\s*$/
  @point ~r/^(\s*)(?:[-*+]|\d{1,3}[.)])\s+(?:\[([ xX])\]\s+)?(\S.*)$/
  @scenario ~r/^\s*(?:Scenario(?: Outline| Template)?|Example):\s*(\S.*)$/

  @doc "A handoff and a page have room for this number."
  def most, do: @most

  @doc """
  Each point or `Scenario` below a heading with the word "Criteria". Without such a heading, each box of the
  text. A box with a check is also a criterion, because a check is no proof.
  """
  def list(text) do
    lines = lines(text || "")
    found = lines |> below_heading() |> parts()
    found = if found == [], do: lines |> parts() |> Enum.filter(& &1.box?), else: found

    found
    |> Enum.map(& &1.text)
    |> Enum.uniq_by(&key/1)
    |> Enum.with_index(1)
    |> Enum.map(fn {text, number} -> %{"id" => "T#{number}", "text" => text} end)
  end

  @doc "The criteria of `now` that are not in `start`: they are new, or they have another text."
  def later(start, now) do
    known = MapSet.new(start, &key(&1["text"]))
    Enum.reject(now, &(key(&1["text"]) in known))
  end

  @doc "The criteria of `start` that the ticket still has."
  def still(start, now) do
    known = MapSet.new(now, &key(&1["text"]))
    Enum.filter(start, &(key(&1["text"]) in known))
  end

  defp key(text), do: text |> String.downcase() |> String.replace(~r/\s+/u, " ")

  # Each line with a mark if it is in a block of code. The lines of the fences and the comments go away.
  defp lines(text) do
    text
    |> String.replace(~r/<!--.*?-->/s, "")
    |> String.split(~r/\r?\n/)
    |> Enum.map_reduce(nil, fn line, fence ->
      mark = with [_, mark] <- Regex.run(~r/^\s*(```|~~~)/, line), do: mark

      cond do
        mark && fence == nil -> {{:fence, ""}, mark}
        mark == fence and fence != nil -> {{:fence, ""}, nil}
        fence -> {{:code, line}, fence}
        true -> {{:text, line}, fence}
      end
    end)
    |> elem(0)
  end

  # A section ends at the next heading of the same level or of a higher one.
  defp below_heading(lines) do
    lines
    |> Enum.map_reduce(nil, fn line, level ->
      case heading(line) do
        nil -> {if(level, do: line), level}
        {depth, _name} when level != nil and depth > level -> {line, level}
        {depth, name} -> {nil, if(name =~ ~r/\bcriteri(?:a|on)\b/i, do: depth)}
      end
    end)
    |> elem(0)
    |> Enum.reject(&is_nil/1)
  end

  defp heading({:text, line}) do
    case {Regex.run(@heading, line), Regex.run(@bold, line)} do
      {[_, marks, name], _} -> {String.length(marks), name}
      {_, [_, name]} -> {7, name}
      _ -> nil
    end
  end

  defp heading(_line), do: nil

  # A point has also its next lines and the points below it. A Scenario ends at an empty line.
  defp parts(lines) do
    {done, open} =
      Enum.reduce(lines, {[], nil}, fn {kind, line} = whole, {done, open} ->
        point = kind == :text && Regex.run(@point, line)
        scenario = kind != :fence && Regex.run(@scenario, line)

        cond do
          scenario ->
            {close(done, open),
             %{kind: :scenario, box?: false, indent: 0, lines: [at(scenario, 1)]}}

          kind == :fence or heading(whole) != nil ->
            {close(done, open), nil}

          String.trim(line) == "" ->
            if open && open.kind == :scenario, do: {close(done, open), nil}, else: {done, open}

          open && open.kind == :scenario ->
            {done, add(open, line)}

          point && (open == nil or String.length(at(point, 1)) <= open.indent + 1) ->
            indent = String.length(at(point, 1))
            box? = at(point, 2) != ""

            {close(done, open),
             %{kind: :point, box?: box?, indent: indent, lines: [at(point, 3)]}}

          point ->
            {done, add(open, at(point, 3))}

          open && line =~ ~r/^\s/ ->
            {done, add(open, line)}

          # A text without a space at its start ends the point.
          true ->
            {close(done, open), nil}
        end
      end)

    done |> close(open) |> Enum.reverse()
  end

  defp at(found, index), do: Enum.at(found, index)
  defp add(open, line), do: %{open | lines: [line | open.lines]}
  defp close(done, nil), do: done

  defp close(done, open) do
    text = open.lines |> Enum.reverse() |> Enum.map_join(" ", &String.trim/1)
    text = text |> String.replace(~r/[\s\x00-\x1f\x7f]+/u, " ") |> String.trim()
    [%{box?: open.box?, text: text} | done]
  end
end
