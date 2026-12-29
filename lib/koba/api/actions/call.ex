defmodule Koba.Api.Actions.Call do
  @moduledoc "Calls the function of an action. Its fields have texts as keys and values, as from a page."
  use Ash.Resource.Actions.Implementation

  @impl true
  def run(input, options, _context) do
    fields =
      for {name, value} <- input.arguments, value != nil, into: %{}, do: {"#{name}", plain(value)}

    # Ash keeps an error of Koba as a value. An exception stays an exception.
    case options[:function].(fields) do
      {:ok, answer} -> {:ok, answer}
      {:error, code, text} -> {:ok, %{error: {code, text}}}
    end
  end

  defp plain(value) when is_boolean(value), do: value
  defp plain(value) when is_atom(value), do: to_string(value)
  defp plain(value), do: value
end
