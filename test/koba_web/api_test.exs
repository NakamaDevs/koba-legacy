defmodule KobaWeb.ApiTest do
  @moduledoc "The access to the API. See `docs/specs/k29-use-koba-from-outside.md`."
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture
  import Phoenix.LiveViewTest

  alias Koba.{Repo, Trackers}

  @addresses ~w(/api/status /api/tickets /api/tickets/example/repo/1 /api/questions)
  @no_key %{
    "error" => %{"code" => "no_key", "text" => "This request does not have the key of Koba."}
  }
  @refused %{
    "error" => %{"code" => "refused", "text" => "Koba does not answer this kind of request."}
  }

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    {home, key} = key!()
    observe!([issue(1), issue(2)])
    watch_actions!()
    conn = %{conn | host: "localhost"}
    %{conn: conn, home: home, key: key, good: with_key(conn, key)}
  end

  defp with_key(conn, key), do: put_req_header(conn, "authorization", "Bearer " <> key)

  defp actions do
    receive do
      {:action, name} -> [name | actions()]
    after
      0 -> []
    end
  end

  # Each answer of the API has these.
  defp body(conn, status) do
    assert conn.halted
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "content-type") == ["application/json; charset=utf-8"]
    names = Enum.map(conn.resp_headers, &elem(&1, 0))
    refute Enum.any?(names, &String.starts_with?(&1, "access-control-"))
    text = response(conn, status)
    # A server sends no text after HEAD.
    if conn.method == "HEAD", do: nil, else: Jason.decode!(text)
  end

  test "K29-AC1 a request with the key gets the status", %{good: good} do
    assert %{"repositories" => [%{"name" => "example/repo", "open" => 2}]} =
             good |> get("/api/status") |> body(200)

    assert actions() == [:status]

    for address <- @addresses, do: good |> get(address) |> body(200)
    assert actions() == [:status, :tickets, :ticket, :questions]
  end

  test "K29-AC1 a real request with the type application/json", %{key: key} do
    headers = [
      {"authorization", "Bearer " <> key},
      {"content-type", "application/json"},
      {"accept", "text/html"}
    ]

    answer = Req.get!("http://127.0.0.1:#{server!()}/api/status", headers: headers)
    assert %{status: 200, body: %{"questions" => 0}} = answer
  end

  test "K29-AC2 a filter, a sort, or a selection changes nothing", %{good: good} do
    for address <- @addresses do
      plain = good |> get(address) |> body(200)

      for query <- [
            "filter[number]=1",
            "sort=-number",
            "fields[state]=number&fields=number",
            "include=runs&page[limit]=1",
            "authorization=x&number=2&owner=other"
          ] do
        assert {address, query, good |> get(address <> "?" <> query) |> body(200)} ==
                 {address, query, plain}
      end
    end
  end

  test "K29-AC4 the repository is the only parameter", %{good: good} do
    observe!("example/other", [issue(3)])
    address = "/api/tickets?repository="
    assert %{"tickets" => [_, _]} = good |> get(address <> "example%2Frepo") |> body(200)

    assert %{"tickets" => [%{"number" => 3}]} =
             good |> get(address <> "example/other") |> body(200)

    assert %{"tickets" => [_, _, _]} = good |> get("/api/tickets") |> body(200)
    actions()

    # A blank name, for example from an empty variable of a script, is not all repositories.
    for query <- [
          "repository[]=example/repo",
          "repository=%ff",
          "repository=%00",
          "repository=",
          "repository",
          "repository=%20",
          "repository=%C2%A0"
        ] do
      assert %{"error" => %{"code" => "wrong_address"}} =
               good |> get("/api/tickets?" <> query) |> body(400)
    end

    assert actions() == []

    # Koba does not change a name.
    assert %{"tickets" => []} = good |> get(address <> "%20example/repo") |> body(200)
  end

  test "K29-AC10 without the key, each address has the same answer", %{conn: conn, key: key} do
    wrong = String.duplicate("a", 43)

    for address <-
          @addresses ++ ~w(/api /api/ /api/none /api/tickets/example/repo/99 /api/open_api),
        method <- [:get, :post, :head],
        conn <- [
          conn,
          with_key(conn, ""),
          with_key(conn, wrong),
          with_key(conn, key <> "a"),
          put_req_header(conn, "authorization", key),
          put_req_header(conn, "authorization", "Basic " <> Base.encode64("koba:" <> key)),
          put_req_header(conn, "x-api-key", key),
          put_req_header(conn, "cookie", "key=" <> key),
          prepend_req_headers(with_key(conn, key), [{"authorization", "Bearer " <> wrong}])
        ] do
      assert conn |> dispatch(@endpoint, method, address) |> body(401) ==
               if(method != :head, do: @no_key)
    end

    for name <- ~w(key api_key access_token authorization) do
      assert conn |> get("/api/status?#{name}=#{key}") |> body(401) == @no_key
    end

    assert actions() == []
  end

  test "K29-AC11 another host, site, proxy, or peer", %{good: good} do
    proxies =
      ~w(forwarded x-forwarded-for x-forwarded-host x-forwarded-proto x-real-ip) ++
        ~w(tailscale-user-login tailscale-anything)

    refused =
      for(
        host <- ["example.test", "computer.example.ts.net", "localhost.example.test"],
        do: %{good | host: host}
      ) ++
        for(name <- proxies, do: put_req_header(good, name, "localhost")) ++
        for(
          origin <- [
            "https://example.test",
            "null",
            "",
            "http://localhost:4000",
            "https://localhost"
          ],
          do: put_req_header(good, "origin", origin)
        ) ++
        for(peer <- [{10, 0, 0, 2}, {100, 64, 0, 9}], do: %{good | remote_ip: peer})

    for conn <- refused, address <- ["/api/none" | @addresses] do
      assert conn |> get(address) |> body(403) == @refused
    end

    assert actions() == []

    for host <- ["localhost", "127.0.0.1", "[::1]", "::1"],
        do: %{good | host: host} |> get("/api/status") |> body(200)

    good |> put_req_header("origin", "http://localhost") |> get("/api/status") |> body(200)
    %{good | remote_ip: {0, 0, 0, 0, 0, 0, 0, 1}} |> get("/api/status") |> body(200)
    assert length(actions()) == 6
  end

  test "K29-AC11 the origin of a real request has its port", %{key: key} do
    port = server!()

    ask = fn origin ->
      headers = [{"authorization", "Bearer " <> key}, {"origin", origin}]
      Req.get!("http://localhost:#{port}/api/status", headers: headers).status
    end

    assert ask.("http://localhost:#{port}") == 200
    assert ask.("http://localhost:#{port + 1}") == 403
    assert ask.("http://localhost") == 403
  end

  test "K29-AC13 a file that is not private refuses the right key", %{good: good, home: home} do
    file = Path.join(home, ".koba/api-key")
    File.chmod!(file, 0o644)
    log = capture_log(fn -> assert good |> get("/api/status") |> body(401) == @no_key end)
    assert log =~ "another user"
    assert actions() == []

    File.rm!(file)
    empty = put_req_header(good, "authorization", "Bearer ")

    for conn <- [good, empty],
        do: assert(capture_log(fn -> conn |> get("/api/status") |> body(401) end) =~ "missing")
  end

  test "K29-AC14 the key is in no answer and in no log", %{key: key} do
    # The server has the page of errors for development.
    port = server!()

    ask = fn method, address, body ->
      Req.request!(
        method: method,
        url: "http://localhost:#{port}#{address}",
        headers: [{"authorization", "Bearer " <> key}, {"content-type", "application/json"}],
        body: body,
        decode_body: false,
        retry: false
      )
    end

    level = Logger.level()
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log(fn ->
        Logger.configure(level: :debug)

        answers = [
          ask.(:get, "/api/status", nil),
          ask.(:get, "/api/status", "{not json"),
          ask.(:post, "/api/status", "{not json"),
          ask.(:get, "/api/tickets/example/repo/99", nil),
          ask.(:get, "/api/none", nil)
        ]

        assert Enum.map(answers, & &1.status) == [200, 200, 405, 404, 404]

        # Without its table, an action has an error.
        Repo.query!("ALTER TABLE repository_reads RENAME TO gone")
        broken = ask.(:get, "/api/status", nil)
        assert broken.status == 500

        assert Jason.decode!(broken.body) == %{
                 "error" => %{
                   "code" => "error",
                   "text" => "Koba has an error. Its log has the reason."
                 }
               }

        for answer <- [broken | answers], do: refute(inspect(answer) =~ key)
        Logger.configure(level: level)
      end)

    assert log =~ "repository_reads"
    refute log =~ key
    refute log =~ "Bearer"
  end

  test "K29-AC14 the page of errors does show a header of another address", %{key: key} do
    port = server!(fn _conn -> raise "Synthetic" end)

    capture_log(fn ->
      headers = [{"authorization", "Bearer " <> key}, {"accept", "text/html"}]
      answer = Req.get!("http://localhost:#{port}/", headers: headers, retry: false)
      # So the test above would see a key that comes to this page.
      assert answer.status == 500 and answer.body =~ key
    end)
  end

  test "K29-AC15 other methods do nothing", %{good: good} do
    rows = fn ->
      for table <-
            ~w(work_runs work_attempts work_questions repository_reads jido_persistence_records),
          {:ok, %{rows: rows}} <- [
            Repo.query("SELECT * FROM #{table} ORDER BY 1", [], mode: :savepoint)
          ],
          do: {table, rows}
    end

    # The agents of the tickets still tidy their own records after the read of the setup.
    Koba.AgentFixture.wait_until(fn ->
      now = rows.()
      receive(do: (:never -> :ok), after: (200 -> now == rows.()))
    end)

    before = rows.()
    assert length(before) >= 4

    for method <- [:post, :put, :patch, :delete, :options, :head],
        address <- ["/api/none" | @addresses] do
      conn = dispatch(good, @endpoint, method, address, %{"repository" => "example/repo"})
      answer = body(conn, 405)
      if method != :head, do: assert(%{"error" => %{"code" => "only_get"}} = answer)
      assert get_resp_header(conn, "allow") == ["GET"]
    end

    # The body cannot name another method.
    conn = post(good, "/api/status", %{"_method" => "GET"})
    body(conn, 405)

    assert actions() == []
    assert rows.() == before
  end

  test "K29-AC15 an unknown ticket and an unknown address give 404", %{good: good} do
    for number <- ["99", "APP-1", "0", "1%00", "%ff", "%zz", "99999999999999999999"] do
      assert %{"error" => %{"code" => "not_found"}} =
               good |> get("/api/tickets/example/repo/" <> number) |> body(404)
    end

    # Koba does not remove a space, so a part with one is another name.
    for ticket <-
          ~w(example/repo/%20 example/repo/%201 example/repo/1%20 example/repo/%C2%A0) ++
            ~w(%20/repo/1 %20example/repo/1 example/%20/1 example/repo%20/1) do
      assert %{"error" => %{"code" => "not_found"}} =
               good |> get("/api/tickets/" <> ticket) |> body(404)
    end

    for address <- ~w(/api /api/none /api/schema /api/open_api /api/tickets/example/repo) do
      assert %{"error" => %{"code" => "no_address"}} = good |> get(address) |> body(404)
    end
  end

  test "K29-AC15 an error of the store is not an unknown ticket", %{good: good} do
    Repo.query!("ALTER TABLE jido_persistence_records RENAME TO gone")

    capture_log(fn ->
      assert %{"error" => %{"code" => "error"}} =
               good |> get("/api/tickets/example/repo/1") |> body(500)
    end)
  end

  test "K29-AC15 a read asks nothing from GitHub, Linear, or Git", %{good: good, home: home} do
    bin = Path.join(home, "bin")
    log = Path.join(home, "programs.log")
    File.mkdir_p!(bin)

    for name <- ~w(git gh) do
      File.write!(Path.join(bin, name), "#!/bin/sh\necho #{name} >> '#{log}'\nexit 1\n")
      File.chmod!(Path.join(bin, name), 0o755)
    end

    path = System.get_env("PATH")
    tokens = for name <- ~w(GITHUB_TOKEN LINEAR_API_KEY), do: {name, System.get_env(name)}
    options = Req.default_options()

    on_exit(fn ->
      System.put_env("PATH", path)

      for {name, value} <- tokens,
          do: if(value, do: System.put_env(name, value), else: System.delete_env(name))

      Req.default_options(options)
    end)

    System.put_env("PATH", bin <> ":" <> path)
    for {name, _} <- tokens, do: System.put_env(name, "synthetic")

    Req.default_options(retry: false, adapter: Koba.ApiFixture)

    for address <- @addresses, do: good |> get(address) |> body(200)
    refute_received :tracker_asked
    refute File.exists?(log)

    # The false tracker and the false programs do see a read.
    {:error, _} = Trackers.ticket("example/repo", "1", Koba.Workspace.config())
    assert_received :tracker_asked
    for name <- ~w(git gh), do: assert(System.find_executable(name) == Path.join(bin, name))
    System.cmd(Path.join(bin, "git"), ["status"])
    assert File.read!(log) == "git\n"
  end

  test "K29-AC22 the pages need no key and call no action", %{conn: conn, good: good} do
    pages =
      ~w(/ /repositories /map /tasks /repository-tasks /tickets /tickets/example/repo/1) ++
        ~w(/plan /agents /steps /sessions)

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    for page <- pages, do: assert({:ok, _, _} = live(conn, page))
    assert actions() == []

    good |> get("/api/status") |> body(200)
    assert actions() == [:status]
  end
end
