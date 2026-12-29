defmodule KobaWeb.AccountSignInController do
  @moduledoc """
  The sign-in of an account: a passkey, GitHub, an invite, a recovery code, and the request for access. Only a
  server has these addresses. See #57.

  An address, a cookie, or an error here can have a secret. So the log gets only the kind of an error.
  """
  use KobaWeb, :controller

  alias Koba.{Accounts, ServerMode, SignIn}
  alias Koba.Accounts.{Github, Limit, Passkeys}
  alias KobaWeb.ReturnPath

  @challenge "__Host-koba-passkey"
  @start "__Host-koba-github"
  @person "__Host-koba-person"
  # A browser takes and removes a cookie with `__Host-` only with these.
  @cookie [path: "/", secure: true, http_only: true, same_site: "Lax"]
  # The wrong tries of one network address in 10 minutes.
  @tries 10
  @later "There are too many tries. Try again later."

  ## A passkey

  @doc "Gives the challenge of a sign-in with a passkey to the script of the page."
  def passkey_start(conn, _params) do
    {challenge, options} = Passkeys.start_use()

    conn
    |> put_resp_cookie(@challenge, challenge, [encrypt: true, max_age: 120] ++ @cookie)
    |> json(options)
  end

  @doc "Checks the answer of the passkey. One challenge is good for one answer."
  def passkey(conn, params) do
    conn = fetch_cookies(conn, encrypted: [@challenge])
    challenge = conn.cookies[@challenge]
    conn = delete_resp_cookie(conn, @challenge, @cookie)

    with false <- Limit.full?({:try, address(conn)}, @tries),
         %Wax.Challenge{} <- challenge,
         {:ok, account} <- Passkeys.finish_use(challenge, params["answer"] || %{}) do
      SignIn.record("passkey", "signed_in", DateTime.utc_now())
      conn |> open(account, true) |> json(%{to: ReturnPath.check(params["to"])})
    else
      true ->
        conn |> put_status(429) |> json(%{error: @later})

      _ ->
        wrong(conn, "passkey")
        conn |> put_status(401) |> json(%{error: "Koba does not know this passkey"})
    end
  end

  ## GitHub

  @doc "Sends the browser to GitHub. GitHub says only who the person is."
  def github(conn, params) do
    to = ReturnPath.check(params["to"])

    with true <- Github.on?(), {:ok, address, start} <- Github.start() do
      start = Map.merge(start, %{to: to, at: System.system_time(:second)})
      options = [encrypt: true, max_age: SignIn.start_seconds()] ++ @cookie
      conn |> put_resp_cookie(@start, start, options) |> redirect(external: address)
    else
      _ -> failed(conn, "The sign-in with GitHub is not set up on this server", to)
    end
  end

  @doc "The return of the browser from GitHub. One start is good for one return."
  def github_return(conn, params) do
    conn = fetch_cookies(conn, encrypted: [@start])
    start = conn.cookies[@start]
    conn = delete_resp_cookie(conn, @start, @cookie)
    now = DateTime.utc_now()

    with %{state: state, at: at, to: to} <- start,
         true <- is_binary(params["state"]) and Plug.Crypto.secure_compare(state, params["state"]),
         true <- (System.system_time(:second) - at) in 0..SignIn.start_seconds(),
         {:ok, try} <- SignIn.claim(state, now, "github"),
         {:ok, id, login} <- Github.finish(Map.take(start, [:state, :code_verifier]), params) do
      case Accounts.github(id, login) do
        {:ok, account} ->
          SignIn.finish(try, "signed_in", now)
          conn |> open(account, false) |> redirect(to: ReturnPath.check(to))

        :not_invited ->
          SignIn.finish(try, "no_access", now)
          person = %{id: id, login: login, at: System.system_time(:second)}

          conn
          |> put_resp_cookie(@person, person, [encrypt: true, max_age: 600] ++ @cookie)
          |> redirect(to: ~p"/sign-in/access")
      end
    else
      _ -> failed(conn, "The sign-in did not work", "/")
    end
  end

  ## The request for access

  @doc "The page of a GitHub account that is not invited. It has one button, and no field."
  def access(conn, _params) do
    case person(conn) do
      {conn, nil} ->
        redirect(conn, to: ~p"/sign-in")

      {conn, person} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> render(:access, page_title: "No access", state: Accounts.request(person.id))
    end
  end

  @doc "Keeps the request. Without a sign-in with GitHub before it, Koba refuses it and stores nothing."
  def ask(conn, _params) do
    case person(conn) do
      {conn, nil} ->
        failed(conn, "Sign in with GitHub first", "/")

      {conn, person} ->
        result = Accounts.ask(person.id, person.login, address(conn))
        if result == :asked, do: SignIn.record("request", "no_access", DateTime.utc_now())

        conn
        |> put_resp_header("cache-control", "no-store")
        |> render(:access, page_title: "No access", state: result)
    end
  end

  defp person(conn) do
    conn = fetch_cookies(conn, encrypted: [@person])

    case conn.cookies[@person] do
      %{id: id, login: _, at: at} = person when is_integer(id) ->
        if (System.system_time(:second) - at) in 0..600, do: {conn, person}, else: {conn, nil}

      _ ->
        {conn, nil}
    end
  end

  ## An invite and a recovery code

  def invite(conn, params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> render(:invite, page_title: "Make an account", code: to_string(params["code"]))
  end

  @doc "Makes the account of an invite. The person then adds a passkey on the page of the account."
  def accept(conn, params) do
    with false <- Limit.full?({:try, address(conn)}, @tries),
         {:ok, account} <- Accounts.accept(params["code"], params["name"]) do
      SignIn.record("invite", "signed_in", DateTime.utc_now())
      conn |> open(account, false) |> redirect(to: ~p"/account")
    else
      true ->
        conn |> put_flash(:error, @later) |> redirect(to: ~p"/sign-in/invite")

      _ ->
        wrong(conn, "invite")

        conn
        |> put_flash(:error, "This invite does not work. An invite works one time, for 7 days.")
        |> redirect(to: ~p"/sign-in/invite")
    end
  end

  def recovery(conn, _params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> render(:recovery, page_title: "Use a recovery code")
  end

  @doc "Signs in with a recovery code. The code works one time, so the person makes a new one after it."
  def recover(conn, params) do
    with false <- Limit.full?({:try, address(conn)}, @tries),
         {:ok, account} <- Accounts.recover(params["code"]) do
      SignIn.record("recovery", "signed_in", DateTime.utc_now())
      conn |> open(account, false) |> redirect(to: ~p"/account")
    else
      true ->
        conn |> put_flash(:error, @later) |> redirect(to: ~p"/sign-in/recovery")

      _ ->
        wrong(conn, "recovery")

        conn
        |> put_flash(:error, "This recovery code does not work")
        |> redirect(to: ~p"/sign-in/recovery")
    end
  end

  ## Small parts

  @doc "Opens the session of an account, and ends the one that the browser had."
  def open(conn, account, confirmed?) do
    settings = ServerMode.settings()
    now = DateTime.utc_now()
    conn = fetch_cookies(conn)

    if old = SignIn.find(settings, conn.cookies[SignIn.cookie()], now),
      do: SignIn.close(old.id_hash)

    id = SignIn.open(settings, now, account.id, confirmed?)

    conn
    |> configure_session(renew: true)
    |> put_resp_cookie(SignIn.cookie(), id, [max_age: SignIn.seconds()] ++ @cookie)
  end

  defp wrong(conn, way) do
    Limit.take({:try, address(conn)}, @tries, 600)
    SignIn.record(way, "refused", DateTime.utc_now())
  end

  defp failed(conn, text, to) do
    conn |> put_flash(:error, text) |> redirect(to: ~p"/sign-in?#{[to: to]}")
  end

  # Only for the limits. The proxy of the server adds the last address of this header.
  defp address(conn) do
    case get_req_header(conn, "x-forwarded-for") do
      [] -> conn.remote_ip |> :inet.ntoa() |> to_string()
      values -> values |> List.last() |> String.split(",") |> List.last() |> String.trim()
    end
  end
end
