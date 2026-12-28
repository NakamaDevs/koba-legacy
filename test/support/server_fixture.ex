defmodule Koba.ServerFixture do
  @moduledoc """
  Koba in the server mode, for the tests of `docs/specs/k36-sign-in-to-the-server.md`. The mode is for the
  complete program, so these tests are not async. All names, accounts, and keys are invented.
  """
  import ExUnit.Callbacks

  alias Koba.{ServerMode, SignIn}

  @host "koba.example.test"

  def host, do: @host
  def origin, do: "https://" <> @host

  def settings(fields \\ []) do
    struct!(
      %ServerMode{
        host: @host,
        issuer: "https://id.example.test",
        subject: "invented-owner",
        client_id: "invented-client",
        client_secret: "invented-secret"
      },
      fields
    )
  end

  @doc "Turns the server mode on until the end of the test."
  def server!(fields \\ []) do
    settings = settings(fields)
    before = Application.fetch_env!(:koba, KobaWeb.Endpoint)
    Application.put_env(:koba, :server_mode, settings)

    # As `config/runtime.exs` does it. Phoenix also checks the `Origin` of a connection.
    change(Keyword.merge(before, check_origin: ["https://" <> settings.host]))
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})

    on_exit(fn ->
      Application.delete_env(:koba, :server_mode)
      change(before)
    end)

    settings
  end

  defp change(config), do: KobaWeb.Endpoint.config_change([{KobaWeb.Endpoint, config}], [])

  @doc "A new session of the owner. Gives the text for the cookie."
  def session!(now \\ DateTime.utc_now()), do: SignIn.open(ServerMode.settings(), now)

  @doc "A request to the server through its proxy, with this session or without one."
  def visitor(conn, id \\ nil) do
    conn = %{conn | host: @host, remote_ip: {192, 0, 2, 7}}
    if id, do: Plug.Test.put_req_cookie(conn, SignIn.cookie(), id), else: conn
  end
end
