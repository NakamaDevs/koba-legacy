defmodule KobaWeb.SignInController do
  @moduledoc """
  The sign-in of the owner, the return from the provider, and "Sign out". Only a server has these addresses.
  See decisions 11 to 18 of `docs/specs/k36-sign-in-to-the-server.md`.

  An address, a cookie, or an error here can have a secret. So the log gets only the kind of an error.
  """
  use KobaWeb, :controller

  require Logger

  alias Koba.{ServerMode, SignIn}
  alias Koba.SignIn.Provider
  alias KobaWeb.{Guard, ReturnPath}

  @start "__Host-koba-start"
  # A browser takes and removes a cookie with `__Host-` only with these.
  @cookie [path: "/", secure: true, http_only: true, same_site: "Lax"]

  @texts %{
    no_access: "This account has no access",
    refused: "The sign-in did not work",
    no_answer: "The sign-in service does not answer. Try again later."
  }
  @results %{
    owner: "signed_in",
    no_access: "no_access",
    refused: "refused",
    no_answer: "no_answer"
  }

  def new(conn, params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> render(:new,
      page_title: "Sign in",
      to: ReturnPath.check(params["to"]),
      github?: Koba.Accounts.Github.on?()
    )
  end

  @doc "Sends the browser to the provider."
  def create(conn, params) do
    to = ReturnPath.check(params["to"])

    case Provider.start(ServerMode.settings()) do
      {:ok, address, start} ->
        start = Map.merge(start, %{to: to, at: System.system_time(:second)})
        options = [encrypt: true, max_age: SignIn.start_seconds()] ++ @cookie
        conn |> put_resp_cookie(@start, start, options) |> redirect(external: address)

      result ->
        failed(conn, result, to)
    end
  end

  @doc "The return of the browser from the provider. One start is good for one return."
  def return(conn, params) do
    conn = fetch_cookies(conn, encrypted: [@start])
    start = conn.cookies[@start]
    conn = delete_resp_cookie(conn, @start, @cookie)

    if own?(start, params["state"]),
      do: finish(conn, start, params),
      else: failed(conn, :refused, "/")
  end

  # Without the start of this browser, the provider gets no question, and the list gets no row.
  defp own?(%{state: state, at: at}, "" <> given) do
    age = System.system_time(:second) - at
    Plug.Crypto.secure_compare(state, given) and age in 0..SignIn.start_seconds()
  end

  defp own?(_start, _given), do: false

  defp finish(conn, start, params) do
    settings = ServerMode.settings()

    with {:ok, try} <- SignIn.claim(start.state, DateTime.utc_now()),
         result =
           Provider.finish(settings, Map.take(start, ~w(state nonce code_verifier)a), params),
         :ok <- SignIn.finish(try, @results[result], DateTime.utc_now()),
         :owner <- result do
      owner(conn, settings, start.to)
    else
      :used -> failed(conn, :refused, start.to)
      result -> failed(conn, result, start.to)
    end
  catch
    kind, reason ->
      Logger.error("The sign-in has an error: #{name(kind, reason)}")
      failed(conn, :refused, start.to)
  end

  defp name(:error, %kind{}), do: inspect(kind)
  defp name(kind, _reason), do: to_string(kind)

  defp owner(conn, settings, to) do
    now = DateTime.utc_now()

    if old = SignIn.find(settings, conn.cookies[SignIn.cookie()], now),
      do: SignIn.close(old.id_hash)

    # The service of the server names the first owner. The owner then adds a passkey (#57).
    id = SignIn.open(settings, now, Koba.Accounts.owner().id)

    conn
    |> configure_session(renew: true)
    |> put_resp_cookie(SignIn.cookie(), id, [max_age: SignIn.seconds()] ++ @cookie)
    |> redirect(to: ReturnPath.check(to))
  end

  # A new address, so that the code of the provider does not stay in the one of the browser.
  defp failed(conn, result, to) do
    conn |> put_flash(:error, @texts[result]) |> redirect(to: ~p"/sign-in?#{[to: to]}")
  end

  def delete(conn, _params) do
    SignIn.close(Guard.session(conn).id_hash)

    conn
    |> clear_session()
    |> delete_resp_cookie(SignIn.cookie(), @cookie)
    |> redirect(to: ~p"/sign-in")
  end
end
