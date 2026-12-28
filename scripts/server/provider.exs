# An invented OpenID provider for the proof. It signs in everybody who comes, as the subject of the settings,
# with an own RSA key. It works in the network of the container of `app`, on port 9100.
#
#   provider.exs SUBJECT
defmodule Proof.Provider do
  @moduledoc false
  use Plug.Router

  @issuer "http://127.0.0.1:9100"
  @client "invented-client"
  @secret "invented-client-secret"

  plug Plug.Parsers, parsers: [:urlencoded]
  plug :match
  plug :dispatch

  def init(options), do: options

  get "/.well-known/openid-configuration" do
    json(conn, 200, %{
      issuer: @issuer,
      # The browser comes through the proxy, and Koba asks on its own computer.
      authorization_endpoint: "https://id.example.test/authorize",
      token_endpoint: @issuer <> "/token",
      jwks_uri: @issuer <> "/keys",
      response_types_supported: ["code"],
      subject_types_supported: ["public"],
      id_token_signing_alg_values_supported: ["RS256"],
      token_endpoint_auth_methods_supported: ["client_secret_basic"]
    })
  end

  get "/authorize" do
    asked = fetch_query_params(conn).query_params

    if asked["client_id"] == @client and asked["code_challenge_method"] == "S256" do
      code = random()
      Agent.update(__MODULE__, &put_in(&1.codes[code], asked))
      query = URI.encode_query(code: code, state: asked["state"])

      conn
      |> put_resp_header("location", asked["redirect_uri"] <> "?" <> query)
      |> send_resp(302, "")
    else
      send_resp(conn, 400, "")
    end
  end

  post "/token" do
    asked = Agent.get_and_update(__MODULE__, &pop_in(&1.codes[conn.body_params["code"]]))
    basic = "Basic " <> Base.encode64(@client <> ":" <> @secret)
    verifier = conn.body_params["code_verifier"] || ""

    if asked && get_req_header(conn, "authorization") == [basic] &&
         url64(:crypto.hash(:sha256, verifier)) == asked["code_challenge"],
       do: json(conn, 200, tokens(asked)),
       else: json(conn, 400, %{error: "invalid_grant"})
  end

  get "/keys" do
    {:RSAPrivateKey, _, n, e, _, _, _, _, _, _, _} = Agent.get(__MODULE__, & &1.key)
    number = &url64(:binary.encode_unsigned(&1))
    json(conn, 200, %{keys: [%{kty: "RSA", kid: "one", use: "sig", alg: "RS256", n: number.(n), e: number.(e)}]})
  end

  match _ do
    send_resp(conn, 404, "")
  end

  defp tokens(asked) do
    %{key: key, subject: subject} = Agent.get(__MODULE__, & &1)
    now = System.system_time(:second)

    claims = %{
      iss: @issuer,
      aud: @client,
      sub: subject,
      iat: now,
      exp: now + 300,
      nonce: asked["nonce"]
    }

    text = part(%{alg: "RS256", kid: "one", typ: "JWT"}) <> "." <> part(claims)
    token = text <> "." <> url64(:public_key.sign(text, :sha256, key))
    %{access_token: random(), token_type: "Bearer", expires_in: 300, id_token: token}
  end

  defp part(map), do: map |> Jason.encode!() |> url64()
  defp url64(data), do: Base.url_encode64(data, padding: false)
  defp random, do: url64(:crypto.strong_rand_bytes(24))

  defp json(conn, status, map) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(map))
  end
end

[subject] = System.argv()
{:ok, _} = Application.ensure_all_started([:bandit, :jason, :public_key])
key = :public_key.generate_key({:rsa, 2048, 65_537})
{:ok, _} = Agent.start_link(fn -> %{key: key, subject: subject, codes: %{}} end, name: Proof.Provider)
{:ok, _} = Bandit.start_link(plug: Proof.Provider, port: 9100, startup_log: false)
IO.puts("ready")
Process.sleep(:infinity)
