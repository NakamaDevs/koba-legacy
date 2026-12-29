defmodule Koba.Walkthrough.Diagram do
  @moduledoc """
  Reads the two kinds of diagrams of a walkthrough, and draws each one as an SVG picture (#45).

  The text of a diagram is the part of Mermaid that a page of GitHub also shows: a `sequenceDiagram` with
  parts, messages and notes, and a `flowchart` with nodes, arrows and `subgraph` for the border to another
  service. Koba draws it itself, without a script of another party. A line that Koba cannot draw is an
  error, so the page never shows less than the text.

  The picture uses the color of the text of the page, so it is correct in the light and in the dark theme.
  It has a `viewBox`, so a small screen shows all of it.
  """

  @arrow ~r/\s*(?:--\s+(?:[^-]|-(?!->))+?\s+-->|-\.\s+.+?\s+\.->|-\.->|-->|---|==>)(?:\s*\|[^|]*\|)?\s*/
  @node ~r/\A([\w.:-]+)\s*(?:(\[\(|\(\[|\[\[|\(\(|\[|\(|\{|>)(.*?)(?:\)\]|\]\)|\]\]|\)\)|\]|\)|\})\s*)?\z/s
  @message ~r/\A([\w.:]+)\s*(-->>|->>|-->|->|--x|-x|--\)|-\))\s*([\w.:]+)\s*:\s*(.*)\z/
  @blocks ~w(alt else opt loop par and critical option break rect end)
  @ignored_sequence ~w(autonumber activate deactivate)
  @ignored_flow ~w(classDef class style linkStyle direction click)

  @doc "`:sequence`, `:flow`, or `:unknown`, from the first line of the text."
  def kind(code) do
    case code |> lines() |> List.first() do
      "sequenceDiagram" <> _ -> :sequence
      "flowchart" <> _ -> :flow
      "graph" <> _ -> :flow
      _ -> :unknown
    end
  end

  defp lines(code) do
    for line <- String.split(code, "\n"),
        line = String.trim(line),
        line != "" and not String.starts_with?(line, "%%"),
        do: line
  end

  @doc "Reads a diagram. Gives `{:ok, model}` or `{:error, text}` with the first line that Koba cannot draw."
  def read(code) do
    case {kind(code), lines(code)} do
      {:sequence, [_ | rest]} -> sequence(rest)
      {:flow, [_ | rest]} -> flow(rest)
      _ -> {:error, "The first line must be sequenceDiagram or flowchart."}
    end
  end

  ## A sequence diagram

  defp sequence(lines) do
    start = %{kind: :sequence, parts: [], steps: []}

    result =
      Enum.reduce_while(lines, start, fn line, model ->
        case sequence_line(line, model) do
          {:ok, model} ->
            {:cont, model}

          :error ->
            {:halt, {:error, "Koba cannot draw the line \"#{String.slice(line, 0, 80)}\"."}}
        end
      end)

    case result do
      {:error, _} = error -> error
      %{steps: []} -> {:error, "The diagram has no message."}
      model -> {:ok, %{model | steps: Enum.reverse(model.steps)}}
    end
  end

  defp sequence_line(line, model) do
    [word | _] = String.split(line, ~r/\s+/, parts: 2)

    cond do
      word in ~w(participant actor) ->
        case Regex.run(~r/\A(?:participant|actor)\s+([\w.:]+)(?:\s+as\s+(.+))?\z/, line) do
          [_, id] -> {:ok, part(model, id, id)}
          [_, id, label] -> {:ok, part(model, id, String.trim(label))}
          _ -> :error
        end

      word == "Note" ->
        case Regex.run(~r/\ANote\s+(?:over|left of|right of)\s+([\w.:,\s]+?)\s*:\s*(.*)\z/, line) do
          [_, ids, text] ->
            id = ids |> String.split(",") |> hd() |> String.trim()
            {:ok, step(part(model, id, id), {:note, id, text})}

          _ ->
            :error
        end

      word in @ignored_sequence ->
        {:ok, model}

      word in @blocks ->
        text = line |> String.replace_prefix(word, "") |> String.trim()
        if word == "end", do: {:ok, model}, else: {:ok, step(model, {:mark, word, text})}

      true ->
        case Regex.run(@message, line) do
          [_, from, arrow, to, text] ->
            model = model |> part(from, from) |> part(to, to)
            {:ok, step(model, {:message, from, to, text, String.starts_with?(arrow, "--")})}

          _ ->
            :error
        end
    end
  end

  defp part(model, id, label) do
    if Enum.any?(model.parts, &(&1.id == id)),
      do: model,
      else: %{model | parts: model.parts ++ [%{id: id, label: label, group: nil}]}
  end

  defp step(model, step), do: %{model | steps: [step | model.steps]}

  ## A flowchart

  defp flow(lines) do
    start = %{kind: :flow, parts: [], edges: [], group: nil}

    result =
      Enum.reduce_while(lines, start, fn line, model ->
        case flow_line(line, model) do
          {:ok, model} ->
            {:cont, model}

          :error ->
            {:halt, {:error, "Koba cannot draw the line \"#{String.slice(line, 0, 80)}\"."}}
        end
      end)

    case result do
      {:error, _} = error -> error
      %{parts: []} -> {:error, "The diagram has no node."}
      model -> {:ok, model |> Map.delete(:group) |> Map.update!(:edges, &Enum.reverse/1)}
    end
  end

  defp flow_line(line, model) do
    line = String.trim_trailing(line, ";")
    [word | _] = String.split(line, ~r/\s+/, parts: 2)

    cond do
      word == "subgraph" ->
        title =
          case Regex.run(~r/\Asubgraph\s+(?:[\w.:-]+\s*)?\[\s*"?(.*?)"?\s*\]\z/, line) do
            [_, title] ->
              title

            _ ->
              line |> String.replace_prefix("subgraph", "") |> String.trim() |> String.trim("\"")
          end

        {:ok, %{model | group: title}}

      line == "end" ->
        {:ok, %{model | group: nil}}

      word in @ignored_flow ->
        {:ok, model}

      String.contains?(line, " & ") ->
        :error

      true ->
        chain(Regex.split(@arrow, line, include_captures: true), model)
    end
  end

  # A node, or a chain: node, arrow, node, arrow, node.
  defp chain([node | rest], model) do
    with {:ok, id, model} <- node(node, model) do
      links(rest, id, model)
    end
  end

  defp links([], _from, model), do: {:ok, model}

  defp links([arrow, node | rest], from, model) do
    with {:ok, to, model} <- node(node, model) do
      edge = %{from: from, to: to, text: arrow_text(arrow), dashed: arrow =~ "."}
      links(rest, to, %{model | edges: [edge | model.edges]})
    end
  end

  defp links(_other, _from, _model), do: :error

  defp arrow_text(arrow) do
    cond do
      found = Regex.run(~r/\|([^|]*)\|/, arrow) -> found |> Enum.at(1) |> clean()
      found = Regex.run(~r/\A\s*--\s+(.+?)\s+-->/, arrow) -> found |> Enum.at(1) |> clean()
      found = Regex.run(~r/\A\s*-\.\s+(.+?)\s+\.->/, arrow) -> found |> Enum.at(1) |> clean()
      true -> nil
    end
  end

  defp node(text, model) do
    case Regex.run(@node, String.trim(text)) do
      [_, id] ->
        {:ok, id, put_node(model, id, nil)}

      [_, id, _open, label] ->
        {:ok, id, put_node(model, id, clean(label))}

      _ ->
        :error
    end
  end

  # The first label of a node stays, and the first border.
  defp put_node(model, id, label) do
    case Enum.find(model.parts, &(&1.id == id)) do
      nil ->
        %{model | parts: model.parts ++ [%{id: id, label: label || id, group: model.group}]}

      %{label: ^id} = old when label != nil ->
        parts = Enum.map(model.parts, &if(&1.id == id, do: %{old | label: label}, else: &1))
        %{model | parts: parts}

      _ ->
        model
    end
  end

  defp clean(text),
    do: text |> String.trim() |> String.trim("\"") |> String.replace(~r/<br\s*\/?>/, " ")

  ## The picture

  @column 160
  @row 34
  @head 34

  @doc "The SVG picture of a model, as a safe text for a page. `label` says what the picture shows."
  def svg(model, label \\ "Diagram")

  def svg(%{kind: :sequence} = model, label) do
    count = length(model.parts)
    width = max(count, 1) * @column
    height = @head + 20 + length(model.steps) * @row + 16
    place = model.parts |> Enum.with_index() |> Map.new(fn {part, i} -> {part.id, i} end)
    x = fn id -> place[id] * @column + div(@column, 2) end

    heads =
      for part <- model.parts do
        cx = x.(part.id)

        [
          ~s(<rect x="#{cx - 70}" y="2" width="140" height="#{@head - 4}" rx="6" fill="none" stroke="currentColor" stroke-width="1.5"/>),
          text(cx, 22, part.label, 20, "middle", 12, "600"),
          ~s(<line x1="#{cx}" y1="#{@head}" x2="#{cx}" y2="#{height - 6}" stroke="currentColor" stroke-opacity="0.35" stroke-dasharray="3 4"/>)
        ]
      end

    rows =
      for {step, index} <- Enum.with_index(model.steps) do
        y = @head + 20 + index * @row + 14
        sequence_row(step, y, x, width)
      end

    frame(width, height, label, [heads, rows])
  end

  def svg(%{kind: :flow} = model, label) do
    levels = levels(model)
    columns = Enum.group_by(model.parts, &levels[&1.id])

    place =
      for {level, parts} <- columns, {part, row} <- Enum.with_index(parts), into: %{} do
        {part.id, {level * 200 + 8, row * 76 + 8}}
      end

    width = (Enum.max(Map.keys(columns)) + 1) * 200
    height = (columns |> Map.values() |> Enum.map(&length/1) |> Enum.max()) * 76 + 8

    edges =
      for edge <- model.edges, {fx, fy} = place[edge.from], {tx, ty} = place[edge.to] do
        flow_edge(edge, {fx, fy}, {tx, ty})
      end

    nodes =
      for part <- model.parts do
        {nx, ny} = place[part.id]

        [
          ~s(<rect x="#{nx}" y="#{ny}" width="150" height="52" rx="8" fill="none" stroke="currentColor" stroke-width="1.5"),
          if(part.group, do: ~s( stroke-dasharray="5 4"), else: ""),
          "/>",
          text(
            nx + 75,
            ny + if(part.group, do: 22, else: 30),
            part.label,
            21,
            "middle",
            12,
            "600"
          ),
          if(part.group,
            do: text(nx + 75, ny + 40, part.group, 24, "middle", 10, "400"),
            else: []
          )
        ]
      end

    frame(width, height, label, [edges, nodes])
  end

  defp sequence_row({:message, from, to, said, dashed}, y, x, _width) when from == to do
    cx = x.(from)

    [
      ~s(<path d="M #{cx} #{y - 6} h 28 v 12 h -22" fill="none" stroke="currentColor" stroke-width="1.5"),
      dash(dashed),
      ~s( marker-end="url(#koba-arrow\)"/>),
      text(cx + 34, y + 4, said, 18, "start", 11, "400")
    ]
  end

  defp sequence_row({:message, from, to, said, dashed}, y, x, _width) do
    {fx, tx} = {x.(from), x.(to)}
    end_x = if tx > fx, do: tx - 2, else: tx + 2
    room = max(div(abs(tx - fx), 7), 12)

    [
      text(div(fx + tx, 2), y - 5, said, room, "middle", 11, "400"),
      ~s(<line x1="#{fx}" y1="#{y}" x2="#{end_x}" y2="#{y}" stroke="currentColor" stroke-width="1.5"),
      dash(dashed),
      ~s( marker-end="url(#koba-arrow\)"/>)
    ]
  end

  defp sequence_row({:note, id, said}, y, x, _width) do
    cx = x.(id)

    [
      ~s(<rect x="#{cx - 72}" y="#{y - 15}" width="144" height="22" rx="3" fill="currentColor" fill-opacity="0.08" stroke="currentColor" stroke-opacity="0.4"/>),
      text(cx, y, said, 22, "middle", 11, "400")
    ]
  end

  defp sequence_row({:mark, word, said}, y, _x, width) do
    [
      ~s(<line x1="4" y1="#{y - 14}" x2="#{width - 4}" y2="#{y - 14}" stroke="currentColor" stroke-opacity="0.4" stroke-dasharray="6 4"/>),
      text(8, y, String.trim("#{word} #{said}"), 60, "start", 11, "600")
    ]
  end

  defp flow_edge(edge, {fx, fy}, {tx, ty}) do
    {x1, y1, x2, y2} =
      cond do
        tx > fx -> {fx + 150, fy + 26, tx - 2, ty + 26}
        tx < fx -> {fx, fy + 26, tx + 152, ty + 26}
        ty > fy -> {fx + 75, fy + 52, tx + 75, ty - 2}
        true -> {fx + 75, fy, tx + 75, ty + 54}
      end

    [
      ~s(<line x1="#{x1}" y1="#{y1}" x2="#{x2}" y2="#{y2}" stroke="currentColor" stroke-width="1.5"),
      dash(edge.dashed),
      ~s( marker-end="url(#koba-arrow\)"/>),
      if(edge.text,
        do:
          text(
            div(x1 + x2, 2),
            div(y1 + y2, 2) - 6,
            edge.text,
            max(div(abs(x2 - x1), 5), 14),
            "middle",
            10,
            "400"
          ),
        else: []
      )
    ]
  end

  defp dash(true), do: ~s( stroke-dasharray="5 4")
  defp dash(_), do: ""

  # The column of each node: the longest way to it. A circle cannot make it longer than the count of nodes.
  defp levels(model) do
    start = Map.new(model.parts, &{&1.id, 0})
    most = max(length(model.parts) - 1, 0)

    Enum.reduce(1..max(length(model.parts), 1), start, fn _, levels ->
      Enum.reduce(model.edges, levels, fn edge, levels ->
        if edge.from != edge.to and levels[edge.to] <= levels[edge.from] and
             not back?(model.edges, edge),
           do: Map.put(levels, edge.to, min(levels[edge.from] + 1, most)),
           else: levels
      end)
    end)
  end

  # An arrow that goes back to a node from which this node comes. The first arrow of the text decides.
  defp back?(edges, edge) do
    index = Enum.find_index(edges, &(&1 == edge))
    earlier = Enum.take(edges, index)
    reach?(earlier, edge.to, edge.from, [])
  end

  defp reach?(_edges, from, to, _seen) when from == to, do: true

  defp reach?(edges, from, to, seen) do
    Enum.any?(edges, fn edge ->
      edge.from == from and edge.to not in seen and reach?(edges, edge.to, to, [from | seen])
    end)
  end

  defp frame(width, height, label, content) do
    [
      ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{width} #{height}" width="#{width}" height="#{height}" role="img" aria-label="#{escape(label)}" style="max-width:100%;height:auto;min-width:#{min(width, 320)}px" font-family="inherit">),
      ~s(<defs><marker id="koba-arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" fill="currentColor"/></marker></defs>),
      content,
      "</svg>"
    ]
    |> IO.iodata_to_binary()
  end

  # A text that is too long gets its end cut in the picture. The element `title` and the paragraph of the
  # walkthrough have all of it.
  defp text(x, y, said, room, anchor, size, weight) do
    said = to_string(said)

    shown =
      if String.length(said) > room,
        do: String.slice(said, 0, max(room - 1, 1)) <> "…",
        else: said

    ~s(<text x="#{x}" y="#{y}" text-anchor="#{anchor}" font-size="#{size}" font-weight="#{weight}" fill="currentColor"><title>#{escape(said)}</title>#{escape(shown)}</text>)
  end

  defp escape(text), do: text |> to_string() |> Plug.HTML.html_escape()
end
