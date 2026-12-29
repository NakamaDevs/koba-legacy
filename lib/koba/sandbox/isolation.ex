defmodule Koba.Sandbox.Isolation do
  @moduledoc """
  The macOS process profile for a fixed synthetic trial.

  It denies network and writes outside the private directory. It denies reads
  under /Users. It does not deny all other host reads or prove VM isolation.
  """

  def profile do
    """
    (version 1)
    (allow default)
    (deny network*)
    (deny file-write*)
    (allow file-write* (subpath (param "SCRATCH")))
    (deny file-read* (subpath "/Users"))
    """
  end
end
