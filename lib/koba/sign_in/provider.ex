defmodule Koba.SignIn.Provider do
  @moduledoc """
  Asks the OpenID provider of the owner who signed in, through `assent`. See decisions 11 to 16 of
  `docs/specs/k36-sign-in-to-the-server.md`.

  An error of `assent` can have a value of the token. So a caller gets only a result, and the log only the
  kind of the error.
  """

  require Logger

  alias Assent.HTTPAdapter
  alias Assent.HTTPAdapter.{HTTPRequest, InvalidResponseError}
  alias Assent.HTTPAdapter.{ServerUnreachableError, UnexpectedResponseError}
  alias Assent.Strategy.OIDC
  alias Koba.ServerMode

  # The oldest token, in seconds.
  @oldest 600

  @doc """
  The address of the provider for the browser, and what the return needs: `state`, `nonce`, and
  `code_verifier`. Without a good answer, this gives `:no_answer` or `:refused`.
  """
  def start(settings) do
    safely(fn ->
      with {:ok, configuration} <- configuration(settings),
           {:ok, %{url: address, session_params: start}} <-
             OIDC.authorize_url([nonce: true] ++ options(settings, configuration)),
           do: {:ok, address, Map.take(start, [:state, :nonce, :code_verifier])}
    end)
  end

  @doc """
  Checks the return of the browser with the start of `start/1`. Gives `:owner`, `:no_access` for another
  account, `:refused`, or `:no_answer`.
  """
  def finish(settings, start, parameters) do
    safely(fn ->
      with {:ok, configuration} <- configuration(settings),
           options = [session_params: start] ++ options(settings, configuration),
           {:ok, %{user: user}} <- OIDC.callback(options, parameters),
           do: if(user["sub"] == settings.subject, do: :owner, else: :no_access)
    end)
  end

  # PKCE and the check of the age are off in `assent` without these options.
  defp options(settings, configuration) do
    [
      base_url: settings.issuer,
      client_id: settings.client_id,
      client_secret: settings.client_secret,
      redirect_uri: "https://#{settings.host}/sign-in/callback",
      openid_configuration: configuration,
      code_verifier: true,
      id_token_signed_response_alg: "RS256",
      id_token_ttl_seconds: @oldest,
      http_adapter: Koba.SignIn.Http
    ]
  end

  # `assent` compares the issuer of a token only with this answer, and not with the setting.
  defp configuration(settings) do
    address = String.trim_trailing(settings.issuer, "/") <> "/.well-known/openid-configuration"
    request = %HTTPRequest{method: :get, url: address, headers: [], body: nil}

    case HTTPAdapter.request(request, http_adapter: Koba.SignIn.Http) do
      {:ok, %{status: 200, body: %{} = configuration}} -> check(configuration, settings)
      {:ok, _} -> :no_answer
      {:error, _} -> :no_answer
    end
  end

  defp check(configuration, settings) do
    addresses = ~w(authorization_endpoint token_endpoint jwks_uri)

    if configuration["issuer"] == settings.issuer and
         Enum.all?(addresses, &ServerMode.address?(configuration[&1])),
       do: {:ok, configuration},
       else: :wrong_configuration
  end

  defp safely(function) do
    case function.() do
      {:ok, _, _} = good -> good
      result when result in [:owner, :no_access] -> result
      {:error, error} -> failed(result(error), kind(error))
      :no_answer -> failed(:no_answer, "no good answer")
      :wrong_configuration -> failed(:refused, "another issuer, or an address without https://")
    end
  catch
    _kind, reason -> failed(:refused, kind(reason))
  end

  defp failed(result, kind) do
    Logger.warning("The sign-in did not work: #{kind}")
    result
  end

  # The provider answered, and it does not accept the code or this client.
  defp result(%InvalidResponseError{response: %{status: status, body: %{"error" => _}}})
       when status in [400, 401, 403],
       do: :refused

  defp result(%kind{})
       when kind in [
              InvalidResponseError,
              ServerUnreachableError,
              UnexpectedResponseError,
              OIDC.InvalidOpenIDConfigurationError
            ],
       do: :no_answer

  defp result(_error), do: :refused

  defp kind(%kind{}), do: inspect(kind)
  defp kind(_reason), do: "an error"
end
