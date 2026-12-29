defmodule Koba.Simulator.Plug do
  @moduledoc """
  The addresses of the simulated outside world, below `/simulator/api`. `Koba.Outside` gives them to the parts
  of Koba that ask GitHub, Linear, Oshaberi or OSV. Without the switch `KOBA_SIMULATE=1`, each one answers 404.

      /simulator/api/github/graphql          GraphQL of GitHub
      /simulator/api/github/...              REST of GitHub
      /simulator/api/linear/graphql          GraphQL of Linear
      /simulator/api/oshaberi/v1/...         the message service for Discord
      /simulator/api/osv/v1/...              the advisories of OSV
      /simulator/api/pilot/...               small answers for the scripts in priv/simulator/bin
  """
  import Plug.Conn

  alias Koba.Simulator.{Github, Linear, Services, World}

  def init(options), do: options

  def call(conn, _options) do
    if Koba.Outside.simulated?() and Process.whereis(World) do
      conn = fetch_query_params(conn)

      body =
        if is_map(conn.body_params) and not is_struct(conn.body_params),
          do: conn.body_params,
          else: %{}

      route(conn, conn.method, conn.path_info, body)
    else
      json(conn, 404, %{"message" => "The simulator is off. Start Koba with KOBA_SIMULATE=1."})
    end
  end

  defp route(conn, "POST", ["github", "graphql"], body), do: give(conn, Github.graphql(body))

  # The accounts of #57: the numeric ID of a name, and the sign-in with GitHub.
  defp route(conn, "GET", ["github", "users", login], _body),
    do: give(conn, Koba.Simulator.Accounts.user(login))

  defp route(conn, "GET", ["github", "user"], _body),
    do: give(conn, Koba.Simulator.Accounts.viewer(get_req_header(conn, "authorization")))

  defp route(conn, "GET", ["github-login", "login", "oauth", "authorize"], _body) do
    case Koba.Simulator.Accounts.authorize(conn.query_params) do
      {:ok, address} ->
        conn |> put_resp_header("location", address) |> send_resp(302, "") |> halt()

      {status, body} ->
        json(conn, status, body)
    end
  end

  defp route(conn, "POST", ["github-login", "login", "oauth", "access_token"], body),
    do: give(conn, Koba.Simulator.Accounts.token(body))

  defp route(conn, method, ["github" | path], body),
    do: give(conn, Github.rest(method, path, body, conn.query_params))

  defp route(conn, "POST", ["linear", "graphql"], body), do: give(conn, Linear.graphql(body))

  defp route(conn, method, ["oshaberi" | path], body),
    do: give(conn, Services.oshaberi(method, path, body))

  # The sources of the inbox (#143), and the thread of Discord with the answers of the owner (#104).
  defp route(conn, method, [service | path], body)
       when service in ["slack", "mail", "monitoring", "discord"],
       do: give(conn, Koba.Simulator.Inbox.answer(service, method, path, body, conn.query_params))

  defp route(conn, method, ["osv" | path], body), do: give(conn, Services.osv(method, path, body))

  # The list of CISA of vulnerabilities that somebody uses now. The pilot has none.
  defp route(conn, "GET", ["cisa"], _body), do: json(conn, 200, %{"vulnerabilities" => []})

  # For the script `gh`: the tests of a commit, one line for each.
  defp route(conn, "GET", ["pilot", "checks", owner, name, sha], _body),
    do: text(conn, 200, Github.check_lines("#{owner}/#{name}", sha))

  # For the script `claude`: what the agent of this ticket does.
  defp route(conn, "GET", ["pilot", "scenario", owner, name, ticket], _body),
    do: text(conn, 200, Services.scenario("#{owner}/#{name}", ticket))

  # A script got a command that it does not know.
  defp route(conn, "POST", ["pilot", "unknown"], body) do
    World.unknown("a script of the pilot", to_string(body["text"]))
    json(conn, 200, %{})
  end

  defp route(conn, method, path, _body) do
    World.unknown("simulator", "#{method} /#{Enum.join(path, "/")}")

    json(conn, 501, %{
      "message" => "The simulator does not know #{method} /#{Enum.join(path, "/")}"
    })
  end

  defp give(conn, {status, body}) when is_binary(body), do: text(conn, status, body)
  defp give(conn, {status, body}), do: json(conn, status, body)

  defp json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
    |> halt()
  end

  defp text(conn, status, body) do
    conn |> put_resp_content_type("text/plain") |> send_resp(status, body) |> halt()
  end
end
