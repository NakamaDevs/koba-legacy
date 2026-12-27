defmodule Koba.Api.Refused do
  @moduledoc """
  An action of a tool that Koba does not do. It has the code and the text of the API, which have no path
  of this computer and nothing of the request.
  """
  use Splode.Error, fields: [:code, :text], class: :invalid

  def message(error), do: "#{error.code}: #{error.text}"

  defimpl AshAi.ToToolError do
    # Ash adds the name of the module to the message of an error.
    def to_tool_error(error), do: "#{error.code}: #{error.text}"
  end
end
