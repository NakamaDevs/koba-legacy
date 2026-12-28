defmodule KobaWeb.ReturnPath do
  @moduledoc """
  The page that the owner opened before the sign-in. It must be a path of Koba, because the text comes from
  an address. See decision 15 of `docs/specs/k36-sign-in-to-the-server.md`.
  """

  @longest 2_000

  @doc "This path, or Home for each other text."
  def check(path), do: if(good?(path), do: path, else: "/")

  # A browser reads `//` and `/\\` as the start of another site, and it removes a tab and a new line.
  def good?("//" <> _), do: false

  def good?("/" <> _ = path) do
    byte_size(path) <= @longest and String.valid?(path) and
      not String.contains?(path, "\\") and not (path =~ ~r/[[:cntrl:]]/u)
  end

  def good?(_other), do: false
end
