defmodule Koba.Api.ToolInput do
  @moduledoc """
  Checks the arguments of a tool before Ash gets them, as the `tool_argument_transformer` of `ash_ai`.
  `ash_ai` ignores an argument outside `input`, and Ash makes the number 7 from the text "7". Here a wrong
  value is always an error, and its text never has the value. See `docs/specs/k33-use-koba-through-mcp.md`.
  """

  alias Koba.Api.{Act, Pages}

  @ticket ~w(repository number)

  @doc "Gives `{:ok, arguments}` or `{:error, text}`."
  def check(tool, arguments, _context) do
    with {:ok, input} <- input(arguments),
         {:ok, input} <- fields(tool.name, input) do
      {:ok, %{"input" => input}}
    else
      {:error, text} -> {:error, "wrong_arguments: " <> text}
    end
  end

  defp input(arguments) when arguments == %{}, do: {:ok, %{}}
  defp input(%{"input" => %{} = input} = all) when map_size(all) == 1, do: {:ok, input}

  defp input(_arguments),
    do: {:error, "All arguments must be in the field input, which is a JSON object."}

  defp fields(:tickets, input), do: known(input, [], ["repository"])

  defp fields(:ticket, input) do
    with {:ok, input} <- known(input, @ticket, ["now"]) do
      if input["now"] in [nil, true, false],
        do: {:ok, input},
        else: {:error, "Koba cannot use the value of now. It must be true or false."}
    end
  end

  defp fields(:page, input), do: Pages.check(input)

  defp fields(:start, input) do
    with {:ok, input} <- known(input, @ticket, ~w(kind place step message)),
         {:ok, _fields} <- Act.check("start", Map.drop(input, @ticket)),
         do: {:ok, input}
  end

  # `Koba.Api.Actions` checks the fields of the action.
  defp fields(:act, input) do
    if Map.keys(input) -- ~w(name fields) == [] and is_binary(Map.get(input, "name", "")) and
         is_map(Map.get(input, "fields", %{})),
       do: {:ok, input},
       else:
         {:error, "The field input can have name, which is a text, and fields, a JSON object."}
  end

  defp fields(_tool, input), do: known(input, [], [])

  defp known(input, needed, optional) do
    input =
      case input do
        # The answers of the API have a number of GitHub as a number.
        %{"number" => number} when is_integer(number) -> %{input | "number" => to_string(number)}
        _ -> input
      end

    cond do
      Map.keys(input) -- (needed ++ optional) != [] ->
        {:error, "The field input has a field that this tool does not know."}

      needed -- Map.keys(input) != [] ->
        {:error, "This tool needs #{Enum.join(needed, " and ")}."}

      wrong = Enum.find(@ticket, &(is_map_key(input, &1) and not name?(input[&1]))) ->
        {:error, "Koba cannot use the value of #{wrong}. #{help(wrong)}"}

      true ->
        {:ok, input}
    end
  end

  defp name?(value),
    do: is_binary(value) and String.printable?(value) and String.trim(value) != ""

  defp help("repository"), do: "It must be a text as owner/name."
  defp help("number"), do: "It must be a number as 7, or a text as APP-7."
end
