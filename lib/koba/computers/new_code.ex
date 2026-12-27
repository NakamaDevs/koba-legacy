defmodule Koba.Computers.NewCode do
  @moduledoc """
  A new code, for the page that made it. An error writes the data of a process to the log, so
  `inspect/1` does not show the text of the code.
  """

  @derive {Inspect, except: [:text]}
  defstruct [:name, :text, :expires_at]
end
