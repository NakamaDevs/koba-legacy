defmodule Koba.Program do
  @moduledoc """
  The only place that starts a program. On a server it refuses this, so a forgotten button cannot start one.
  See decision 23 of `docs/specs/k36-sign-in-to-the-server.md`.
  """

  alias Koba.ServerMode

  @doc "`System.cmd/3`"
  def cmd(program, arguments, options \\ []) do
    refuse!()
    System.cmd(program, arguments, options)
  end

  @doc "`Port.open/2`"
  def open(name, options) do
    refuse!()
    Port.open(name, options)
  end

  defp refuse!, do: if(ServerMode.on?(), do: raise(ServerMode.text()))
end
