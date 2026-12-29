defmodule Koba.Inspection.RexDemo do
  @moduledoc false
  def open_tabs(_), do: {:ok, ["window:demo"]}
  def state(_), do: :yes
end
