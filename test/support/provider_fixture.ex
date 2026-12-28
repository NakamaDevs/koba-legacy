defmodule Koba.ProviderFixture do
  @moduledoc """
  An invented OpenID provider on a free port of loopback, with real RSA keys, for the tests of
  `docs/specs/k36-sign-in-to-the-server.md`. It has one good answer, and a test can change each part of it.
  """
  import ExUnit.Callbacks

  @doc "Starts the provider. Gives its address and its process."
  def provider! do
    key = :public_key.generate_key({:rsa, 2048, 65_537})
    state = %{key: key, change: %{}, asked: [], codes: %{}}
    agent = start_supervised!({Agent, fn -> state end}, id: make_ref())
    port = Koba.ApiFixture.server!(&answer(&1, agent))
    issuer = "http://127.0.0.1:#{port}"
    Agent.update(agent, &Map.put(&1, :issuer, issuer))
    %{issuer: issuer, agent: agent}
  end

  @doc """
  Changes an answer. The names are `:configuration`, `:keys`, and `:token` with a function of the connection
  that answers in its place, `:claims` and `:header` with a function of the map, and `:sign` with a function
  of the text.
  """
  def change!(provider, name, value),
    do: Agent.update(provider.agent, &put_in(&1, [:change, name], value))

  def good!(provider), do: Agent.update(provider.agent, &%{&1 | change: %{}})

  @doc "The requests that the provider got, as `{path, parameters}`."
  def asked(provider), do: provider.agent |> Agent.get(& &1.asked) |> Enum.reverse()

  @doc """
  What the page of the provider does after its user signed in. `address` is the one from Koba. Gives the
  parameters for the return.
  """
  def approve(provider, address, subject \\ "invented-owner") do
    query = URI.decode_query(URI.parse(address).query)
    code = Base.url_encode64(:crypto.strong_rand_bytes(12))

    Agent.update(
      provider.agent,
      &put_in(&1, [:codes, code], Map.put(query, "subject", subject))
    )

    %{"code" => code, "state" => query["state"]}
  end

  # The server

  defp answer(conn, agent) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    form = URI.decode_query(body)
    Agent.update(agent, &%{&1 | asked: [{conn.request_path, form} | &1.asked]})
    state = Agent.get(agent, & &1)

    case conn.request_path do
      "/.well-known/openid-configuration" ->
        state.change[:configuration] || (&configuration(&1, state))

      "/keys" ->
        state.change[:keys] || (&json(&1, 200, %{keys: [public(state.key)]}))

      "/token" ->
        state.change[:token] || (&token(&1, form, state))
    end
    |> then(& &1.(conn))
  end

  defp configuration(conn, state), do: json(conn, 200, configuration(state.issuer))

  def configuration(issuer) do
    %{
      issuer: issuer,
      authorization_endpoint: issuer <> "/authorize",
      token_endpoint: issuer <> "/token",
      jwks_uri: issuer <> "/keys"
    }
  end

  defp token(conn, form, state) do
    ask = state.codes[form["code"]]
    basic = "Basic " <> Base.encode64("invented-client:invented-secret")

    challenge =
      :sha256 |> :crypto.hash(form["code_verifier"] || "") |> Base.url_encode64(padding: false)

    if ask && ask["code_challenge"] == challenge && ask["code_challenge_method"] == "S256" &&
         ask["redirect_uri"] == form["redirect_uri"] &&
         Plug.Conn.get_req_header(conn, "authorization") == [basic],
       do:
         json(conn, 200, %{
           access_token: "invented-access-token",
           token_type: "Bearer",
           id_token: id_token(ask, state)
         }),
       else: json(conn, 400, %{error: "invalid_grant"})
  end

  defp id_token(ask, state) do
    now = System.system_time(:second)

    claims = %{
      "iss" => state.issuer,
      "sub" => ask["subject"],
      "aud" => ask["client_id"],
      "exp" => now + 300,
      "iat" => now,
      "nonce" => ask["nonce"],
      "name" => "Invented Name",
      "email" => "invented@example.test"
    }

    header = %{"alg" => "RS256", "typ" => "JWT", "kid" => "one"}
    claims = (state.change[:claims] || (& &1)).(claims)
    header = (state.change[:header] || (& &1)).(header)
    text = encode(Jason.encode!(header)) <> "." <> encode(Jason.encode!(claims))
    sign = state.change[:sign] || (&:public_key.sign(&1, :sha256, state.key))
    text <> "." <> encode(sign.(text))
  end

  def public(key) do
    n = key |> elem(2) |> :binary.encode_unsigned() |> encode()

    %{
      kty: "RSA",
      use: "sig",
      alg: "RS256",
      kid: "one",
      n: n,
      e: encode(:binary.encode_unsigned(elem(key, 3)))
    }
  end

  defp encode(text), do: Base.url_encode64(text, padding: false)

  def json(conn, status, map) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(map))
  end
end
