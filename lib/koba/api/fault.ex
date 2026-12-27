defmodule Koba.Api.Fault do
  @moduledoc """
  Writes an unexpected error of the API to the log. The text of an error can have a value of the request,
  and so can a place in the code, so both stay out. See `docs/specs/k31-act-from-outside.md`.
  """

  require Logger

  @doc "Writes the name of the error and its places. With `text: true`, also its text."
  def log(kind, reason, stack, options \\ [])

  # `Plug.Router` puts an exception in another one.
  def log(_kind, %Plug.Conn.WrapperError{} = error, _stack, options),
    do: log(error.kind, error.reason, error.stack, options)

  def log(kind, reason, stack, options) do
    about =
      if options[:text],
        do: Exception.format(kind, reason, places(stack)),
        else: name(kind, reason) <> "\n" <> Exception.format_stacktrace(places(stack))

    Logger.error("The API has an error: " <> about)
  end

  defp name(_kind, reason) when is_exception(reason), do: inspect(reason.__struct__)

  # An error of Erlang, for example a wrong argument, has no name of its own yet.
  defp name(:error, reason), do: inspect(Exception.normalize(:error, reason, []).__struct__)
  defp name(kind, _reason), do: to_string(kind)

  # The place of an error can have the values of a call.
  defp places(stack) do
    for {module, name, arguments, place} <- stack,
        do: {module, name, if(is_list(arguments), do: length(arguments), else: arguments), place}
  end
end
