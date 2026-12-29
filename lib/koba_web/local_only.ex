defmodule KobaWeb.LocalOnly do
  @moduledoc """
  The pages about Jido are only on your computer. On a server, they have the status 404. It is the opposite of
  `KobaWeb.ServerOnly`. See `docs/specs/k45-see-what-jido-does.md`.
  """

  def init(options), do: options

  def call(conn, _options) do
    if Koba.ServerMode.on?(),
      do: raise(Phoenix.Router.NoRouteError, conn: conn, router: KobaWeb.Router),
      else: conn
  end
end
