defmodule KobaWeb.GuestAccess do
  @moduledoc """
  What a guest of a server can ask. A guest reads the projects that the owner selected on the page of the
  guest, and changes only the own account. Each other address is closed, also for a request that no page
  offers. See decision 4 of #57.
  """

  alias Koba.Accounts

  # The pages of a guest. They show no agent, no notification, and no other repository.
  @views [KobaWeb.GuestLive, KobaWeb.AccountLive]
  @pages ["guest", "account", "live", "phoenix"]

  @doc "If the session can make this request. Each request of the owner is permitted."
  def permits?(conn, session) do
    Accounts.role(session) == :owner or guest?(conn)
  end

  defp guest?(%{method: method, path_info: [first | _]}) when method in ["GET", "HEAD"],
    do: first in @pages

  defp guest?(%{method: "POST", path_info: ["sign-out"]}), do: true
  defp guest?(_conn), do: false

  @doc "If a guest can open this live page."
  def view?(view), do: view in @views
end
