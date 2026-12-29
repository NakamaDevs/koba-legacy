defmodule KobaWeb.PrivateAccess do
  @moduledoc """
  Checks the private site before Phoenix handles a request or opens a socket.
  The gateway must restrict the clients that can reach it. Koba sees the gateway
  as the peer when it ends HTTPS. See `docs/specs/k81-private-site.md`.
  """
  import Plug.Conn

  alias Koba.ServerMode

  @doc """
  The private site needs an exact peer address in `:private_site_peers`.
  Only the existing checks can give a session or a connector access.
  """
  def call(conn, next) do
    if not ServerMode.on?() or allowed?(conn) do
      next.(conn)
    else
      conn |> put_resp_header("cache-control", "no-store") |> send_resp(403, "") |> halt()
    end
  end

  # The address of the socket. `conn.remote_ip` and the headers can come from a client.
  defp allowed?(conn) do
    case get_peer_data(conn) do
      %{address: address} when is_tuple(address) ->
        address = plain(address)
        if site?(conn), do: approved?(address), else: health?(conn) and loopback?(address)

      _ ->
        false
    end
  end

  defp site?(conn), do: String.downcase(conn.host) == ServerMode.host()

  defp approved?(address) do
    case Application.get_env(:koba, :private_site_peers) do
      peers when is_list(peers) -> Enum.any?(peers, &(plain(&1) == address))
      _ -> false
    end
  end

  # The health check of the container asks its own loopback address, and not the name of the site.
  # A gateway on loopback sends this name, so it still needs an approved address. The answer is only "ok".
  defp health?(conn), do: conn.method == "GET" and conn.path_info == ["health"]

  defp loopback?({127, _, _, _}), do: true
  defp loopback?(address), do: address == {0, 0, 0, 0, 0, 0, 0, 1}

  # A listener for IPv6 and IPv4 gives an IPv4 peer in the form of IPv6.
  defp plain({0, 0, 0, 0, 0, 0xFFFF, _, _} = address), do: :inet.ipv4_mapped_ipv6_address(address)
  defp plain(address), do: address
end
