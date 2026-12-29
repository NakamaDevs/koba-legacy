defmodule Koba.Api.Size do
  @moduledoc """
  Makes an answer that has at most `limit/0` bytes, and says how to read the rest. See
  `docs/specs/k52-read-everything-through-mcp.md`.
  """

  alias Koba.Api.Answer

  # An application such as Claude Code warns above 10,000 tokens.
  @limit 30_000
  # The items that one call reads for one part.
  @most 200
  @longest_text 6_000
  @longest_list 30

  def limit, do: @limit

  @doc "A list of a page. `map` makes the item of the answer, and only for the items that the answer has."
  def part(items, map \\ & &1),
    do: %{
      total: length(items),
      read: fn from, count -> items |> Enum.slice(from, count) |> Enum.map(map) end
    }

  @doc """
  Adds the parts to `head`. `fields` are the arguments of the request, and `next` in `more` has them too.
  Without an offset, a part with `tail: true` starts with its last items.
  """
  def answer(head, parts, fields) do
    head = clean(head)
    # `more` has the filters one time for each part.
    reserved = 200 + length(parts) * (250 + bytes(fields))
    room = @limit - bytes(head) - reserved

    {parts, more, _room} =
      parts
      |> Enum.sort_by(fn {_name, part} -> part.total end)
      |> Enum.with_index()
      |> Enum.reduce({%{}, [], room}, fn {{name, part}, index}, {done, more, room} ->
        {from, items, used} = take(part, fields["offset"], div(room, length(parts) - index))
        {Map.put(done, name, items), rest(name, part, from, items, fields) ++ more, room - used}
      end)

    Map.merge(head, %{parts: parts, more: Enum.sort_by(more, & &1.part)})
  end

  @doc "Cuts the one list of an older answer when it is too long. `next` is the input of the tool `page`."
  def cut(answer, list, next) do
    if bytes(answer) <= @limit do
      answer
    else
      items = answer[list]
      room = @limit - bytes(%{answer | list => []}) - 200 - bytes(next)
      {kept, _used} = fit(items, room)
      more = %{part: list, offset: 0, shown: length(kept), total: length(items), next: next}
      answer |> Map.put(list, kept) |> Map.put(:more, [more])
    end
  end

  defp take(%{tail: true, total: total} = part, nil, room) do
    from = max(total - @most, 0)
    {kept, used} = from |> part.read.(@most) |> Enum.map(&clean/1) |> Enum.reverse() |> fit(room)
    {total - length(kept), Enum.reverse(kept), used}
  end

  defp take(part, offset, room) do
    from = offset || 0
    {kept, used} = from |> part.read.(@most) |> Enum.map(&clean/1) |> fit(room)
    {from, kept, used}
  end

  defp rest(name, part, from, items, fields) do
    shown = length(items)
    next = fields |> Map.put("part", name) |> Map.put("offset", from + shown)

    cond do
      part[:tail] && fields["offset"] == nil && from > 0 ->
        [about(name, part, from, shown, %{next | "offset" => 0})]

      from + shown < part.total ->
        [about(name, part, from, shown, next)]

      true ->
        []
    end
  end

  defp about(name, part, from, shown, next),
    do: %{part: name, offset: from, shown: shown, total: part.total, next: next}

  # The first item is always there, so each call goes on.
  defp fit([], _room), do: {[], 0}

  defp fit([first | rest], room) do
    first = if bytes(first) > room, do: clean(first, 200, 5), else: first

    {kept, used} =
      Enum.reduce_while(rest, {[first], bytes(first) + 1}, fn item, {kept, used} ->
        size = bytes(item) + 1

        if used + size > room,
          do: {:halt, {kept, used}},
          else: {:cont, {[item | kept], used + size}}
      end)

    {Enum.reverse(kept), used}
  end

  defp bytes(value), do: value |> Jason.encode_to_iodata!() |> IO.iodata_length()

  # Without the paths of this computer, and with a mark where a text or a list is not complete.
  defp clean(value, text \\ @longest_text, list \\ @longest_list)

  defp clean(value, text, _list) when is_binary(value) do
    value = Answer.clean(value)
    more = String.length(value) - text
    if more > 0, do: String.slice(value, 0, text) <> " [#{more} more characters]", else: value
  end

  defp clean(value, text, list) when is_list(value) do
    {kept, rest} = Enum.split(value, list)
    kept = Enum.map(kept, &clean(&1, text, list))
    if rest == [], do: kept, else: kept ++ ["[#{length(rest)} more]"]
  end

  defp clean(%{__struct__: _} = value, _text, _list), do: value

  defp clean(%{} = value, text, list),
    do: Map.new(value, fn {key, item} -> {key, clean(item, text, list)} end)

  defp clean(value, _text, _list), do: value
end
