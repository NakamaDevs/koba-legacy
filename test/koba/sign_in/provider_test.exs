defmodule Koba.SignIn.ProviderTest do
  @moduledoc "What Koba accepts from an OpenID provider. See `docs/specs/k36-sign-in-to-the-server.md`."
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Koba.ProviderFixture
  import Koba.ServerFixture, only: [settings: 1]

  alias Koba.SignIn.Provider

  @moduletag :capture_log

  setup do
    provider = provider!()
    %{provider: provider, settings: settings(issuer: provider.issuer)}
  end

  defp start!(settings) do
    assert {:ok, address, start} = Provider.start(settings)
    {address, start}
  end

  # A complete sign-in with the present answers of the provider.
  defp sign_in(%{provider: provider, settings: settings}, subject \\ "invented-owner") do
    {address, start} = start!(settings)
    Provider.finish(settings, start, approve(provider, address, subject))
  end

  test "K36-AC3 the question has PKCE, a state, and a nonce, and the owner gets in", context do
    {address, start} = start!(context.settings)
    query = URI.decode_query(URI.parse(address).query)
    assert String.starts_with?(address, context.provider.issuer <> "/authorize?")

    assert %{
             "response_type" => "code",
             "scope" => "openid",
             "client_id" => "invented-client",
             "code_challenge_method" => "S256",
             "redirect_uri" => "https://koba.example.test/sign-in/callback"
           } = query

    for name <- ~w(state nonce code_challenge), do: assert(byte_size(query[name]) >= 22)
    refute address =~ start.code_verifier
    {_, other} = start!(context.settings)
    for name <- [:state, :nonce, :code_verifier], do: assert(start[name] != other[name])

    assert Provider.finish(context.settings, start, approve(context.provider, address)) == :owner

    assert {"/token", %{"code_verifier" => verifier}} =
             List.keyfind(asked(context.provider), "/token", 0)

    assert verifier == start.code_verifier
  end

  test "K36-AC5 another account gets no access, also with the same name", context do
    for subject <- ["other", "Invented-owner", "invented-owner ", ""],
        do: assert(sign_in(context, subject) == :no_access)
  end

  test "K36-AC6 a wrong token gives no session", context do
    %{provider: provider} = context
    now = System.system_time(:second)
    other = :public_key.generate_key({:rsa, 2048, 65_537})

    claims = [
      %{"iss" => "https://other.example.test"},
      %{"iss" => provider.issuer <> "/"},
      %{"aud" => "other-client"},
      %{"aud" => ["invented-client", "other-client"]},
      %{"aud" => []},
      %{"azp" => "other-client"},
      %{"nonce" => "other"},
      %{"nonce" => 1},
      %{"exp" => now - 1},
      %{"exp" => now},
      %{"iat" => now - 601},
      %{"iat" => "now"},
      %{"sub" => 1}
    ]

    for change <- claims do
      change!(provider, :claims, &Map.merge(&1, change))
      assert sign_in(context) in [:refused, :no_access], inspect(change)
    end

    for missing <- ~w(iss sub aud exp iat nonce) do
      change!(provider, :claims, &Map.delete(&1, missing))
      assert sign_in(context) == :refused, missing
    end

    good!(provider)

    for header <- [
          %{"alg" => "none"},
          %{"alg" => "HS256"},
          %{"alg" => "RS512"},
          %{"alg" => nil},
          %{"kid" => "two"}
        ] do
      change!(provider, :header, &Map.merge(&1, header))
      assert sign_in(context) == :refused, inspect(header)
    end

    good!(provider)

    # The secret of the client and the public key are not keys for a signature.
    signs = [
      fn _ -> "" end,
      fn _ -> "wrong" end,
      &:public_key.sign(&1, :sha256, other),
      &:public_key.sign(&1 <> "a", :sha256, other)
    ]

    for sign <- signs do
      change!(provider, :sign, sign)
      assert sign_in(context) == :refused
    end

    change!(provider, :header, &%{&1 | "alg" => "HS256"})
    change!(provider, :sign, &:crypto.mac(:hmac, :sha256, "invented-secret", &1))
    assert sign_in(context) == :refused

    good!(provider)
    assert sign_in(context) == :owner
  end

  test "K36-AC6 a wrong return gives no session", context do
    %{provider: provider, settings: settings} = context
    {address, start} = start!(settings)
    good = approve(provider, address)

    for wrong <- [
          %{good | "state" => "other"},
          Map.delete(good, "state"),
          Map.delete(good, "code"),
          %{good | "code" => "other"},
          %{good | "code" => ["a"]},
          %{good | "state" => %{"a" => "b"}},
          %{"state" => good["state"], "error" => "access_denied"},
          %{}
        ],
        do: assert(Provider.finish(settings, start, wrong) == :refused, inspect(wrong))

    # Another browser has another verifier and another nonce.
    {_, other} = start!(settings)

    for name <- [:code_verifier, :nonce],
        do: assert(Provider.finish(settings, Map.put(start, name, other[name]), good) == :refused)
  end

  test "K36-AC6 a provider with another issuer, or an address without HTTPS, is refused",
       context do
    %{provider: provider, settings: settings} = context
    good = configuration(provider.issuer)

    for change <- [
          %{issuer: provider.issuer <> "/"},
          %{issuer: "https://other.example.test"},
          %{token_endpoint: "http://id.example.test/token"},
          %{jwks_uri: "http://id.example.test/keys"},
          %{authorization_endpoint: "javascript:alert(1)"}
        ] do
      change!(provider, :configuration, &json(&1, 200, Map.merge(good, change)))
      assert Provider.start(settings) == :refused, inspect(change)
    end
  end

  # Each answer that is not a good one.
  defp bad do
    [
      &json(&1, 500, %{error: "server_error"}),
      &json(&1, 404, %{}),
      &json(&1, 200, []),
      &(&1 |> Plug.Conn.put_resp_header("location", "/keys") |> json(302, %{})),
      &Plug.Conn.send_resp(&1, 200, "a page"),
      &(&1
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, "{")),
      &json(&1, 200, %{a: String.duplicate("a", 1_000_001)})
    ]
  end

  test "K36-AC9 a provider with an error, a redirect, or no JSON does not answer", context do
    %{provider: provider, settings: settings} = context

    for {bad, index} <- Enum.with_index(bad()) do
      change!(provider, :configuration, bad)
      assert Provider.start(settings) == :no_answer, "configuration #{index}"
      good!(provider)

      for name <- [:configuration, :keys, :token] do
        {address, start} = start!(settings)
        change!(provider, name, bad)
        result = Provider.finish(settings, start, approve(provider, address))
        assert result == :no_answer, "#{name} #{index}: #{result}"
        good!(provider)
      end
    end
  end

  test "K36-AC9 a slow provider has 5 seconds for the complete answer", context do
    test = self()

    # It sends one byte each 0.2 s, so each part is fast.
    slow = fn conn ->
      conn = Plug.Conn.send_chunked(conn, 200)

      Enum.reduce_while(1..100, conn, fn _, conn ->
        Process.sleep(200)

        case Plug.Conn.chunk(conn, " ") do
          {:ok, conn} -> {:cont, conn}
          _ -> {:halt, send(test, :closed) && conn}
        end
      end)
    end

    change!(context.provider, :configuration, slow)
    {time, result} = :timer.tc(fn -> Provider.start(context.settings) end, :millisecond)
    assert result == :no_answer
    assert time in 4_500..6_000
    assert_receive :closed, 2_000
    assert length(asked(context.provider)) == 1
  end

  test "K36-AC9 a provider that is off does not answer", context do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    assert Provider.start(%{context.settings | issuer: "http://127.0.0.1:#{port}"}) == :no_answer
  end

  test "K36-AC18 no value goes to the log", context do
    log =
      capture_log(fn ->
        {address, start} = start!(context.settings)
        good = approve(context.provider, address)
        change!(context.provider, :claims, &%{&1 | "nonce" => %{"a" => "secret nonce"}})
        assert Provider.finish(context.settings, start, good) == :refused
        send(self(), {:values, [good["code"] | Map.values(start)]})
      end)

    assert_received {:values, values}
    assert log =~ "sign-in"

    for value <- ["invented-secret", "secret nonce", "Invented Name" | values],
        do: refute(log =~ value)
  end
end
