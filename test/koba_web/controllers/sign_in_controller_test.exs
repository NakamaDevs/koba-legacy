defmodule KobaWeb.SignInControllerTest do
  @moduledoc "The sign-in with an invented provider. See `docs/specs/k36-sign-in-to-the-server.md`."
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ProviderFixture
  import Koba.ServerFixture

  alias Koba.{Repo, SignIn}

  @moduletag :capture_log
  @start "__Host-koba-start"

  setup do
    provider = provider!()
    %{provider: provider, settings: server!(issuer: provider.issuer)}
  end

  # The button "Sign in". Gives the browser and the address of the provider.
  defp press(conn, to \\ "/") do
    conn = conn |> visitor() |> put_req_header("origin", origin())
    conn = post(conn, "/sign-in", %{"to" => to})
    {conn, redirected_to(conn)}
  end

  # The browser has the cookies of the answer before.
  defp return(before, parameters) do
    before |> recycle() |> visitor() |> get("/sign-in/callback?" <> URI.encode_query(parameters))
  end

  defp sign_in(conn, provider, to \\ "/", subject \\ "invented-owner") do
    {conn, address} = press(conn, to)
    return(conn, approve(provider, address, subject))
  end

  # The text on the page after a try that did not work.
  defp shown(conn) do
    assert conn.resp_cookies[SignIn.cookie()] == nil
    assert "/sign-in" <> _ = way = redirected_to(conn)
    refute way =~ "code="
    page = conn |> recycle() |> visitor() |> get(way) |> html_response(200)

    page
    |> LazyHTML.from_document()
    |> LazyHTML.query("#sign-in-error")
    |> LazyHTML.text()
    |> String.trim()
  end

  test "K36-AC3 the owner comes back to the page with its query", context do
    %{conn: conn, provider: provider} = context
    way = conn |> visitor() |> get("/tickets?repos=example%2Frepo&state=open") |> redirected_to()
    page = conn |> visitor() |> get(way) |> html_response(200) |> LazyHTML.from_document()
    [to] = page |> LazyHTML.query("#sign-in-form input[name=to]") |> LazyHTML.attribute("value")
    assert to == "/tickets?repos=example%2Frepo&state=open"

    {conn, address} = press(conn, to)
    query = URI.decode_query(URI.parse(address).query)

    assert %{"scope" => "openid", "response_type" => "code", "code_challenge_method" => "S256"} =
             query

    assert query["redirect_uri"] == origin() <> "/sign-in/callback"
    for name <- ~w(state nonce code_challenge), do: assert(byte_size(query[name]) >= 16)

    start = conn.resp_cookies[@start]
    assert %{secure: true, http_only: true, same_site: "Lax", path: "/", max_age: 600} = start
    refute start.value =~ query["state"]

    conn = return(conn, approve(provider, address))
    assert redirected_to(conn) == to
    assert conn.resp_cookies[@start].max_age == 0
    cookie = conn.resp_cookies[SignIn.cookie()]
    assert %{secure: true, http_only: true, same_site: "Lax", path: "/", max_age: 86_400} = cookie
    refute Map.has_key?(cookie, :domain)
    assert conn |> recycle() |> visitor() |> get(to) |> html_response(200) =~ "Tickets"
    assert [%{result: "signed_in"}] = SignIn.list()
  end

  test "K36-AC4 an address of another site leads to Home", %{conn: conn, provider: provider} do
    for to <- [
          "https://example.test",
          "//example.test",
          "/\\example.test",
          "\\\\example.test",
          "/\t/example.test",
          "/a\nb",
          "/a\u0085",
          "javascript:alert(1)",
          "",
          "tickets",
          "/" <> String.duplicate("a", 2_000)
        ],
        do: assert(conn |> sign_in(provider, to) |> redirected_to() == "/", inspect(to))

    longest = "/" <> String.duplicate("a", 1_999)
    assert conn |> sign_in(provider, longest) |> redirected_to() == longest
    # Not a text.
    assert conn |> visitor() |> get("/sign-in?to[]=a") |> html_response(200)
  end

  test "K36-AC5 another account has no access, and leaves nothing", context do
    log =
      capture_log(fn ->
        conn = sign_in(context.conn, context.provider, "/", "other-account")
        assert shown(conn) == "This account has no access"
      end)

    assert [%{result: "no_access"}] = SignIn.list()
    assert Repo.all(SignIn.Session) == []
    rows = inspect(Repo.all(SignIn.Try))

    for text <- ["other-account", "Invented Name", "invented@example.test"],
        do: refute(log <> rows =~ text)
  end

  test "K36-AC6 a wrong answer gives no session", %{conn: conn, provider: provider} do
    change!(provider, :claims, &Map.put(&1, "nonce", "wrong"))
    assert conn |> sign_in(provider) |> shown() == "The sign-in did not work"
    good!(provider)
    assert [%{result: "refused"}] = SignIn.list()

    # The owner pressed "Cancel" there.
    {browser, address} = press(conn)
    %{"state" => state} = approve(provider, address)
    failed = return(browser, %{"error" => "access_denied", "state" => state})
    assert shown(failed) == "The sign-in did not work"
    assert length(SignIn.list()) == 2

    # Without the start of this browser, nobody asks the provider, and the list gets nothing.
    {browser, address} = press(conn)
    answer = approve(provider, address)
    asked = length(asked(provider))

    for {from, parameters} <- [
          {conn, answer},
          {browser, Map.put(answer, "state", "wrong")},
          {browser, Map.delete(answer, "state")},
          {browser, %{"state[]" => answer["state"], "code" => answer["code"]}}
        ],
        do: assert(from |> return(parameters) |> shown() == "The sign-in did not work")

    assert length(asked(provider)) == asked
    assert length(SignIn.list()) == 2

    # One time it is good, and the second time not.
    assert browser |> return(answer) |> redirected_to() == "/"
    assert browser |> return(answer) |> shown() == "The sign-in did not work"
    assert length(SignIn.list()) == 3
  end

  test "K36-AC6 a start is over after 10 minutes", %{conn: conn, provider: provider} do
    for {age, good?} <- [{590, true}, {602, false}, {-60, false}] do
      {browser, address} = press(conn)
      answer = approve(provider, address)
      # The same start, with another time.
      read = browser |> recycle() |> visitor() |> with_key()
      start = Plug.Conn.fetch_cookies(read, encrypted: [@start]).cookies[@start]
      old = %{start | at: System.system_time(:second) - age}

      other =
        conn |> with_key() |> Plug.Conn.put_resp_cookie(@start, old, encrypt: true, max_age: 600)

      value = other |> Plug.Conn.send_resp(200, "") |> Map.fetch!(:resp_cookies)
      conn = conn |> put_req_cookie(@start, value[@start].value) |> return(answer)
      assert conn.resp_cookies[SignIn.cookie()] != nil == good?, "#{age}"
    end
  end

  defp with_key(conn),
    do: %{conn | secret_key_base: KobaWeb.Endpoint.config(:secret_key_base)}

  test "K36-AC9 the provider does not answer", %{conn: conn, provider: provider} do
    text = "The sign-in service does not answer. Try again later."
    owner = session!()
    {started, address} = press(conn)
    answer = approve(provider, address)

    for {status, body} <- [{500, "{}"}, {200, "<html>"}, {302, ""}] do
      change!(provider, :configuration, &Plug.Conn.send_resp(&1, status, body))
      {pressed, way} = press(conn, "/plan")
      assert way == "/sign-in?to=%2Fplan"
      assert shown(pressed) == text
    end

    assert started |> return(answer) |> shown() == text
    assert [%{result: "no_answer"}] = SignIn.list()
    # A session that exists continues.
    assert (conn |> visitor(owner) |> get("/tickets")).status == 200
  end

  test "K36-AC7 a new sign-in ends the old session of this browser", context do
    %{conn: conn, provider: provider} = context
    [old, other] = [session!(), session!()]
    {started, address} = press(conn)
    browser = put_req_cookie(recycle(started), SignIn.cookie(), old)
    query = URI.encode_query(approve(provider, address))
    conn = browser |> visitor() |> get("/sign-in/callback?" <> query)
    new = conn.resp_cookies[SignIn.cookie()].value
    now = DateTime.utc_now()

    assert SignIn.find(context.settings, old, now) == nil
    for id <- [new, other], do: assert(SignIn.find(context.settings, id, now))
  end

  test "K36-AC7 the button ends the session", %{conn: conn, settings: settings} do
    [id, other] = [session!(), session!()]
    page = conn |> visitor(id) |> get("/tickets")
    html = page |> html_response(200) |> LazyHTML.from_document()

    [token] =
      html |> LazyHTML.query("#sign-out input[name=_csrf_token]") |> LazyHTML.attribute("value")

    send = fn token, enforce ->
      page
      |> recycle()
      |> visitor(id)
      |> put_req_header("origin", origin())
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, not enforce)
      |> post("/sign-out", %{"_csrf_token" => token})
    end

    # The form has the token of the page.
    assert_error_sent 403, fn -> send.("wrong", true) end
    assert SignIn.find(settings, id, DateTime.utc_now())

    conn = send.(token, true)
    assert redirected_to(conn) == "/sign-in"
    assert %{max_age: 0, secure: true, path: "/"} = conn.resp_cookies[SignIn.cookie()]
    assert SignIn.find(settings, id, DateTime.utc_now()) == nil
    assert SignIn.find(settings, other, DateTime.utc_now())
  end

  test "K36-AC18 no secret is in a log, a page, or the database", context do
    %{conn: conn, provider: provider} = context
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    {{secrets, tries}, log} =
      with_log([level: :debug], fn ->
        {started, address} = press(conn)
        query = URI.decode_query(URI.parse(address).query)
        answer = approve(provider, address)
        good = return(started, answer)
        id = good.resp_cookies[SignIn.cookie()].value

        {failed, address} = press(conn)
        change!(provider, :claims, &Map.put(&1, "aud", "wrong"))
        other = approve(provider, address)
        failed = return(failed, other)
        good!(provider)

        # An error in the process, after the claim.
        {broken, address} = press(conn)
        last = approve(provider, address)
        Repo.query!("alter table sign_in_sessions rename to away")
        broken = return(broken, last)
        Repo.query!("alter table away rename to sign_in_sessions")
        assert shown(broken) == "The sign-in did not work"

        verifiers = for {"/token", form} <- asked(provider), do: form["code_verifier"]
        assert length(verifiers) == 3

        {["invented-secret", "invented-access-token", "invented-owner", id, query["nonce"]] ++
           Enum.map([answer, other, last], & &1["code"]) ++ verifiers, [good, failed, broken]}
      end)

    # The page after each try, and the list for the owner.
    show = fn tried, path ->
      tried |> recycle() |> visitor() |> get(path) |> html_response(200)
    end

    [good, failed, broken] = for tried <- tries, do: show.(tried, redirected_to(tried))
    list = show.(hd(tries), "/sign-ins")
    for wrong <- [failed, broken], do: assert(wrong =~ "The sign-in did not work")
    page = Enum.join([good, failed, broken, list])
    rows = inspect({Repo.all(SignIn.Session), Repo.all(SignIn.Try)}, limit: :infinity)
    assert log =~ "The sign-in has an error"

    for secret <- secrets,
        {name, text} <- [log: log, page: page, rows: rows],
        do: refute(text =~ secret, "#{name} has a secret")
  end
end
