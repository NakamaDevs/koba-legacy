defmodule KobaWeb.DatabaseDown do
  @moduledoc """
  The page while the database does not answer. It needs no database and loads itself again, so it goes away
  by itself. `Koba.Work.Server` knows if the database answers. See
  `docs/specs/k46-stay-up-on-a-busy-computer.md`.
  """
  import Plug.Conn

  alias Koba.Database

  @page """
  <!DOCTYPE html>
  <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <meta http-equiv="refresh" content="5" />
      <title>Koba waits for its database</title>
      <style>
        :root { color-scheme: light dark; }
        body { font: 16px/1.6 system-ui, sans-serif; margin: 0; padding: 15vh 1.5rem 0; }
        main { max-width: 34rem; margin: 0 auto; }
        h1 { font-size: 1.5rem; line-height: 1.3; }
      </style>
    </head>
    <body>
      <main id="database-down">
        <h1>The database does not answer</h1>
        <p>Koba works, and it tries again by itself. The computer is possibly very busy.</p>
        <p>The agents go on, and Koba saves their results later. This page loads itself again.</p>
      </main>
    </body>
  </html>
  """

  def init(options), do: options

  # A hook of an agent gets its usual answer, and a socket tries again by itself.
  def call(conn, _options) do
    page? =
      conn.method in ["GET", "HEAD"] and
        List.first(conn.path_info) not in ["live", "phoenix", "hooks"]

    if page? and Database.down?(), do: down(conn), else: conn
  end

  defp down(conn) do
    conn
    |> put_resp_header("retry-after", "5")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/html")
    |> send_resp(503, @page)
    |> halt()
  end
end
