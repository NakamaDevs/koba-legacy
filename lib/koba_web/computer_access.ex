defmodule KobaWeb.ComputerAccess do
  @moduledoc """
  Guards the address of the connectors, `/computer`. A socket runs before all plugs, so
  `KobaWeb.Endpoint` asks this module first. See decision 6 of `docs/specs/k34-many-computers.md`.

  A request here has a code or a key in a header. So an error in it never goes to the page of errors for
  development, and the log gets only the kind of the error.
  """
  import Plug.Conn

  require Logger

  alias Koba.ServerMode

  @doc """
  Calls the function only for a request of a program on this computer. A server also accepts another computer
  and the headers of its proxy, but only with its own name. See decision 21 of
  `docs/specs/k36-sign-in-to-the-server.md`.
  """
  def call(%{path_info: ["computer" | _]} = conn, function) do
    if known?(conn) and get_req_header(conn, "origin") == [],
      do: guard(conn, function),
      else: conn |> send_resp(403, "") |> halt()
  end

  def call(conn, function), do: function.(conn)

  defp known?(conn) do
    if ServerMode.on?(),
      do: String.downcase(conn.host) == ServerMode.host(),
      else: KobaWeb.Access.local?(conn)
  end

  # Only the status 401 ends a connector, so an error here lets it try again.
  defp guard(conn, function) do
    function.(conn)
  catch
    kind, reason ->
      name = if is_exception(reason), do: inspect(reason.__struct__), else: kind
      # An address below this one that is not there has the status 404.
      status = if is_exception(reason), do: Plug.Exception.status(reason), else: 500
      if status >= 500, do: Logger.error("The connection of a computer has an error: #{name}")
      conn |> send_resp(status, "") |> halt()
  end
end
