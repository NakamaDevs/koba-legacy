defmodule Koba.Simulator.Graphql do
  @moduledoc """
  Reads only what the simulator needs of a GraphQL text: the first fields of the operation, each with its
  alias and its arguments. The simulator answers each such field with all that it knows about the thing, and
  Koba takes the parts that it asked for. So a new query of Koba mostly works without a change here.
  """

  @doc "If the text is a mutation."
  def mutation?(query), do: String.trim_leading(query) =~ ~r/\Amutation\b/

  @doc """
  The first fields, as maps with `:name`, `:key` (the alias, or the name) and `:arguments`. A variable has its
  value, and the fields of an input object are in the same map as the other arguments.
  """
  def fields(query, variables) do
    query
    |> body()
    |> first_level()
    |> then(&Regex.scan(~r/(?:(\w+)\s*:\s*)?\b(\w+)\s*(?:\(((?:[^()]|\([^()]*\))*)\))?/, &1))
    |> Enum.map(fn found ->
      [_, key, name | rest] = found

      %{
        name: name,
        key: if(key == "", do: name, else: key),
        arguments: arguments(List.first(rest) || "", variables)
      }
    end)
    |> Enum.reject(&(&1.name in ["on", "__typename"]))
  end

  @doc "The arguments in a text such as `owner: $owner, first: 10`, as a map with text keys."
  def arguments(text, variables) do
    ~r/(\w+)\s*:\s*(\$\w+|"(?:[^"\\]|\\.)*"|-?\d+(?:\.\d+)?|true|false|null|[A-Z_]+\b)/
    |> Regex.scan(text)
    |> Map.new(fn [_, name, value] -> {name, value(value, variables)} end)
  end

  defp value("$" <> name, variables), do: variables[name]
  defp value("\"" <> _ = text, _variables), do: Jason.decode!(text)
  defp value("true", _), do: true
  defp value("false", _), do: false
  defp value("null", _), do: nil

  defp value(text, _variables) do
    case Integer.parse(text) do
      {number, ""} -> number
      _ -> text
    end
  end

  # The text after the header of the operation.
  defp body(query) do
    query = String.replace(query, ~r/#[^\n]*/, "")

    case Regex.run(
           ~r/\A\s*(?:query|mutation)\b[^({]*(?:\((?:[^()]|\([^()]*\))*\))?\s*\{(.*)\}\s*\z/s,
           query
         ) do
      [_, body] -> body
      nil -> query |> String.trim() |> String.trim_leading("{") |> String.trim_trailing("}")
    end
  end

  # Only the text outside of each selection of a field. The arguments stay, also when they have braces.
  defp first_level(text), do: first_level(text, 0, 0, [])

  defp first_level("", _braces, _parens, kept),
    do: kept |> Enum.reverse() |> IO.iodata_to_binary()

  defp first_level(<<char::utf8, rest::binary>>, braces, parens, kept) do
    cond do
      char == ?( and braces == 0 -> first_level(rest, braces, parens + 1, [<<char::utf8>> | kept])
      char == ?) and braces == 0 -> first_level(rest, braces, parens - 1, [<<char::utf8>> | kept])
      parens > 0 -> first_level(rest, braces, parens, [<<char::utf8>> | kept])
      char == ?{ -> first_level(rest, braces + 1, parens, [" " | kept])
      char == ?} -> first_level(rest, braces - 1, parens, kept)
      braces > 0 -> first_level(rest, braces, parens, kept)
      true -> first_level(rest, braces, parens, [<<char::utf8>> | kept])
    end
  end
end
