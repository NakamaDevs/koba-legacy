defmodule Koba.Accounts.Github do
  @moduledoc """
  What Koba asks GitHub about a person: who signs in, and the numeric ID of a name. The sign-in asks for no
  scope, so it gives Koba no access to a repository and no email address. See #57.

  The settings come from the environment of the server: `KOBA_GITHUB_CLIENT_ID`,
  `KOBA_GITHUB_CLIENT_SECRET`, and `KOBA_GITHUB_OWNER_IDS` with the numeric IDs of the owners. An error here
  can have a value of the token, so a caller gets only a result.
  """

  require Logger

  alias Assent.Strategy.OAuth2
  alias Koba.{Outside, ServerMode}

  @doc "The settings of the sign-in with GitHub, or nil without them."
  def settings do
    given = Application.get_env(:koba, :accounts_github, [])
    id = given[:client_id] || System.get_env("KOBA_GITHUB_CLIENT_ID")
    secret = given[:client_secret] || System.get_env("KOBA_GITHUB_CLIENT_SECRET")

    if text?(id) and text?(secret), do: %{client_id: id, client_secret: secret}
  end

  def on?, do: settings() != nil

  @doc "The numeric IDs of GitHub that the server makes owners."
  def owners do
    given = Application.get_env(:koba, :accounts_github, [])[:owner_ids]
    text = given || System.get_env("KOBA_GITHUB_OWNER_IDS") || ""

    for part <- String.split(to_string(text), [",", " "], trim: true),
        {id, ""} <- [Integer.parse(part)],
        do: id
  end

  @doc "The address of GitHub for the browser, and the start that `finish/2` needs."
  def start do
    safely(fn ->
      with {:ok, %{url: address, session_params: start}} <- OAuth2.authorize_url(options()),
           do: {:ok, address, Map.take(start, [:state, :code_verifier])}
    end)
  end

  @doc "Checks the return of the browser. Gives `{:ok, id, login}`, `:refused`, or `:no_answer`."
  def finish(start, parameters) do
    safely(fn ->
      with {:ok, %{user: %{"id" => id, "login" => login}}}
           when is_integer(id) and is_binary(login) <-
             OAuth2.callback([session_params: start] ++ options(), parameters),
           do: {:ok, id, login}
    end)
  end

  defp options do
    settings = settings() || %{client_id: "", client_secret: ""}

    [
      client_id: settings.client_id,
      client_secret: settings.client_secret,
      redirect_uri: ServerMode.origin() <> "/sign-in/github/callback",
      base_url: Outside.url(:github_rest),
      authorize_url: Outside.url(:github_login) <> "/login/oauth/authorize",
      token_url: Outside.url(:github_login) <> "/login/oauth/access_token",
      user_url: "/user",
      # No scope: GitHub then says only who the person is.
      authorization_params: [],
      client_authentication_method: :client_secret_post,
      code_verifier: true,
      http_adapter: Koba.SignIn.Http
    ]
  end

  @doc "The numeric ID and the present spelling of a GitHub name: `{:ok, %{id:, login:}}`, or an error with a text."
  def lookup(login) do
    name = login |> to_string() |> String.trim() |> String.trim_leading("@")

    if name =~ ~r/\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})\z/ do
      [
        url: Outside.url(:github_rest) <> "/users/" <> name,
        user_agent: "koba",
        receive_timeout: 10_000,
        retry: false
      ]
      |> Kernel.++(auth())
      |> Outside.new()
      |> Req.get()
      |> case do
        {:ok, %{status: 200, body: %{"id" => id, "login" => login, "type" => "User"}}}
        when is_integer(id) ->
          {:ok, %{id: id, login: login}}

        {:ok, %{status: 200}} ->
          {:error, "#{name} is not the account of a person"}

        {:ok, %{status: 404}} ->
          {:error, "GitHub has no account with the name #{name}"}

        _ ->
          {:error, "GitHub does not answer. Try again later."}
      end
    else
      {:error, "This is not a name of GitHub"}
    end
  end

  defp auth do
    case safe_token() do
      nil -> []
      token -> [auth: {:bearer, token}]
    end
  end

  # The name is public, so a read without a token is also good.
  defp safe_token do
    Koba.GitHub.Token.read()
  rescue
    _ -> nil
  catch
    _, _ -> nil
  end

  defp safely(function) do
    case function.() do
      {:ok, _, _} = good -> good
      {:error, %kind{}} -> failed(inspect(kind))
      _ -> failed("no good answer")
    end
  catch
    _kind, _reason -> failed("an error")
  end

  defp failed(kind) do
    Logger.warning("The sign-in with GitHub did not work: #{kind}")
    :refused
  end

  defp text?(value), do: is_binary(value) and String.trim(value) != ""
end
