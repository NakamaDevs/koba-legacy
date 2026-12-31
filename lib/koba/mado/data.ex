defmodule Koba.Mado.Data do
  @moduledoc """
  Draws an answer of Koba, such as a page of `Koba.Api.Pages` or the result of an action, as headings, names
  with values, and lists. It knows no page. Each value is plain text. See `docs/specs/k102-mado-a2ui.md`.
  """

  alias Koba.Mado.Ui

  @deepest 2
  @keys 40

  @doc "The nodes of a value. A list shows `limit` items, and then says how many more it has."
  def nodes(id, value, limit, depth \\ 0)

  def nodes(id, %{} = map, limit, depth) when not is_struct(map) do
    {simple, nested} =
      map
      |> Enum.sort_by(fn {key, _value} -> to_string(key) end)
      |> Enum.take(@keys)
      |> Enum.split_with(fn {_key, value} -> scalar?(value) end)

    facts =
      for {key, value} <- simple,
          value not in [nil, ""],
          do: Ui.fact("#{id}_#{key}", name(key), value, 1_000)

    parts =
      for {key, value} <- nested, value not in [[], %{}] do
        if depth >= @deepest do
          [Ui.fact("#{id}_#{key}", name(key), short(value), 600)]
        else
          [
            Ui.text(
              "#{id}_#{key}_title",
              heading(key, value),
              if(depth == 0, do: "heading", else: "muted")
            )
            | nodes("#{id}_#{key}", value, limit, depth + 1)
          ]
        end
      end

    facts ++ List.flatten(parts)
  end

  def nodes(id, list, limit, depth) when is_list(list) do
    shown = Enum.take(list, limit)
    rest = length(list) - length(shown)

    items =
      if Enum.all?(shown, &scalar?/1) do
        [Ui.text("#{id}_all", Enum.map_join(shown, ", ", &Ui.plain(&1, 200)), "body", 2_000)]
      else
        for {item, index} <- Enum.with_index(shown) do
          Ui.card(
            "#{id}_#{index}",
            Ui.column("#{id}_#{index}_in", nodes("#{id}_#{index}", item, limit, depth + 1))
          )
        end
      end

    items ++ if(rest > 0, do: [Ui.text("#{id}_rest", "#{rest} more.", "muted")], else: [])
  end

  def nodes(id, value, _limit, _depth), do: [Ui.text("#{id}_value", value, "body", 2_000)]

  @doc "If a list of the value has more items than `limit`."
  def cut?(value, limit) when is_list(value),
    do: length(value) > limit or Enum.any?(Enum.take(value, limit), &cut?(&1, limit))

  def cut?(%{} = value, limit) when not is_struct(value),
    do: Enum.any?(Map.values(value), &cut?(&1, limit))

  def cut?(_value, _limit), do: false

  defp heading(key, value) when is_list(value), do: "#{name(key)} (#{length(value)})"
  defp heading(key, _value), do: name(key)

  defp name(key), do: key |> to_string() |> String.replace("_", " ")

  defp short(value) do
    case Jason.encode(value) do
      {:ok, text} -> text
      _ -> inspect(value, limit: 20)
    end
  end

  defp scalar?(value),
    do: is_binary(value) or is_number(value) or is_atom(value) or is_struct(value)
end
