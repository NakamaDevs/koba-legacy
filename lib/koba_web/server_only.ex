defmodule KobaWeb.ServerOnly do
  @moduledoc "The addresses of the sign-in are only on a server. On one computer, they have the status 404."

  def init(options), do: options

  def call(conn, _options) do
    if Koba.ServerMode.on?(),
      do: conn,
      else: raise(Phoenix.Router.NoRouteError, conn: conn, router: KobaWeb.Router)
  end
end
