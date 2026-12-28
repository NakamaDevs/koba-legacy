defmodule KobaWeb.SignedInTest do
  @moduledoc """
  The live pages of a session and their real connections, on a free port. See
  `docs/specs/k36-sign-in-to-the-server.md`.
  """
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture, only: [home!: 0, issue: 2, observe!: 1, server!: 0]
  import Koba.ServerFixture, except: [server!: 0]
  import Phoenix.LiveViewTest, only: [live: 2, live_redirect: 2]

  alias Koba.{Repo, ServerFixture, SignIn}

  setup context do
    home!()
    start_supervised!(Koba.Jido)
    settings = ServerFixture.server!(host: context[:host] || host())
    observe!([issue(7, title: "Before")])
    %{port: server!(), settings: settings}
  end

  # A page as a browser opens it: the request, the connection, and the join. The test gets its data.
  defp open(port, id) do
    {html, cookie} = request(port, "/tickets", "#{SignIn.cookie()}=#{id}")
    join(port, html, cookie)
  end

  # Gives the page, and the cookies of the browser after it.
  defp request(port, path, cookie) do
    headers = [host: host(), cookie: cookie]
    page = Req.get!("http://127.0.0.1:#{port}#{path}", headers: headers, redirect: false)
    assert page.status == 200

    new = for set <- page.headers["set-cookie"] || [], do: hd(String.split(set, ";"))
    names = for text <- new, do: hd(String.split(text, "="))

    old =
      for text <- String.split(cookie, "; "), hd(String.split(text, "=")) not in names, do: text

    {page.body, Enum.join(old ++ new, "; ")}
  end

  defp join(port, html, cookie) do
    html = LazyHTML.from_document(html)

    value = fn query, name ->
      html |> LazyHTML.query(query) |> LazyHTML.attribute(name) |> hd()
    end

    token = value.("meta[name='csrf-token']", "content")
    topic = "lv:" <> value.("[data-phx-main]", "id")
    session = value.("[data-phx-main]", "data-phx-session")
    static = value.("[data-phx-main]", "data-phx-static")

    socket = websocket(port, URI.encode_query(vsn: "2.0.0", _csrf_token: token), cookie)

    join = %{
      url: origin() <> "/tickets",
      params: %{_csrf_token: token, _mounts: 0},
      session: session,
      static: static
    }

    :ok = :gen_tcp.send(socket, frame(Jason.encode!(["1", "1", topic, "phx_join", join])))
    :inet.setopts(socket, active: true)
    assert until(socket, "Before") =~ "Before"
    socket
  end

  defp websocket(port, query, cookie) do
    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])

    :ok =
      :gen_tcp.send(socket, """
      GET /live/websocket?#{query} HTTP/1.1\r
      Host: #{host()}\r
      Origin: #{origin()}\r
      Cookie: #{cookie}\r
      Connection: Upgrade\r
      Upgrade: websocket\r
      Sec-WebSocket-Version: 13\r
      Sec-WebSocket-Key: #{Base.encode64("0123456789abcdef")}\r
      \r
      """)

    {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(socket, 0, 5_000)
    socket
  end

  # A frame of a client has a mask, and zeros change nothing.
  defp frame(text) when byte_size(text) in 126..65_535,
    do: <<1::1, 0::3, 1::4, 1::1, 126::7, byte_size(text)::16, 0::32>> <> text

  # The data until this text.
  defp until(socket, text, data \\ "") do
    if data =~ text do
      data
    else
      receive do
        {:tcp, ^socket, more} -> until(socket, text, data <> more)
      after
        5_000 -> flunk("The page did not get #{text}")
      end
    end
  end

  # The data until the connection closes, in this time.
  defp until_closed(socket, time) do
    receive do
      {:tcp, ^socket, more} -> more <> until_closed(socket, time)
      {:tcp_closed, ^socket} -> ""
    after
      time -> flunk("The connection is still open")
    end
  end

  defp pages, do: for(%{pid: pid} <- Phoenix.LiveView.Debug.list_liveviews(), do: pid)

  # A browser always writes the name with small letters.
  @tag host: "Koba.Example.TEST"
  test "K36-AC3 a page gets its connection when PHX_HOST has capital letters", context do
    assert context.settings.host == host()
    open(context.port, session!())
  end

  test "K36-AC7 the page of the sign-in does not end the session of an open page", context do
    %{port: port, settings: settings} = context
    id = session!()
    {html, cookie} = request(port, "/tickets", "#{SignIn.cookie()}=#{id}")
    :gen_tcp.close(join(port, html, cookie))

    # Another tab of the same browser opens the sign-in. Then the first page connects again.
    {_html, cookie} = request(port, "/sign-in", cookie)
    socket = join(port, html, cookie)

    # "Sign out" still finds this connection.
    SignIn.close(SignIn.find(settings, id, DateTime.utc_now()).id_hash)
    assert until_closed(socket, 1_000) =~ "/sign-in"
  end

  test "K36-AC7 all pages of the session close in one second", %{conn: conn, port: port} do
    [id, other] = [session!(), session!()]
    one = open(port, id)
    [page] = pages()
    busy = open(port, id)
    [stopped] = pages() -- [page]
    third = open(port, other)

    # This page does not answer.
    :sys.suspend(stopped)
    conn = conn |> visitor(id) |> put_req_header("origin", origin())
    assert conn |> post("/sign-out") |> redirected_to() == "/sign-in"

    # The time starts at the answer. The change has its own process, so a slow database does not count.
    start = System.monotonic_time(:millisecond)
    change = Task.async(fn -> observe!([issue(7, title: "Later")]) end)

    texts = for socket <- [one, busy], do: until_closed(socket, 1_000)
    assert System.monotonic_time(:millisecond) - start < 1_000
    assert hd(texts) =~ "/sign-in"
    for text <- texts, do: refute(text =~ "Later")
    Task.await(change)

    # The other session gets the change.
    assert until(third, "Later") =~ "Later"
    assert (conn |> recycle() |> visitor(id) |> get("/tickets")).status == 302
    assert (conn |> recycle() |> visitor(other) |> get("/tickets")).status == 200
  end

  test "K36-AC8 the page closes at the end of the session", %{conn: conn, port: port} do
    # On a busy computer, the page needs some seconds to open before the end.
    id = session!(DateTime.add(DateTime.utc_now(), -86_400 + 10))
    socket = open(port, id)
    assert until_closed(socket, 12_000) =~ "/sign-in"
    assert (conn |> visitor(id) |> get("/tickets")).status == 302
  end

  test "K36-AC8 another provider, client, or subject ends each session", context do
    id = session!()

    for {field, value} <- [
          issuer: "https://other.example.test",
          client_id: "other",
          subject: "other"
        ] do
      Application.put_env(:koba, :server_mode, Map.put(context.settings, field, value))
      assert (context.conn |> visitor(id) |> get("/tickets")).status == 302
    end

    Application.put_env(:koba, :server_mode, context.settings)
    assert (context.conn |> visitor(id) |> get("/tickets")).status == 200
  end

  test "K36-AC1 a move between pages checks the session again", %{conn: conn} do
    {:ok, view, _html} = conn |> visitor(session!()) |> live("/tickets")
    Repo.delete_all(SignIn.Session)
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live_redirect(view, to: "/plan")
  end
end
