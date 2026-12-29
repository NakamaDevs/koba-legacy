defmodule KobaWeb.ApiTest do
  @moduledoc "The access to the API. See `docs/specs/k29-use-koba-from-outside.md`."
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture
  import Phoenix.LiveViewTest

  alias Koba.{Repo, Trackers}

  @addresses ~w(/api/status /api/tickets /api/tickets/example/repo/1 /api/questions) ++
               ~w(/api/actions /api/pages /api/pages/home /api/pages/errors?state=all)
  @acts ~w(/api/tickets/example/repo/1/start /api/tickets/example/repo/1/stop /api/questions/1/answer) ++
          ~w(/api/mcp /api/actions/queue_pause)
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
    assert actions() == [:status, :tickets, :ticket, :questions, :page, :page, :page]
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
    # An address of K52 refuses a field that it does not know. See K52-AC9.
    for address <- @addresses, not String.starts_with?(address, "/api/pages") do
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
          @addresses ++
            @acts ++ ~w(/api /api/ /api/none /api/tickets/example/repo/99 /api/open_api),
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

    for conn <- refused, address <- ["/api/none" | @addresses] ++ @acts do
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

  defp rows do
    for table <-
          ~w(work_runs work_attempts work_questions repository_reads jido_persistence_records),
        {:ok, %{rows: rows}} <- [
          Repo.query("SELECT * FROM #{table} ORDER BY 1", [], mode: :savepoint)
        ],
        do: {table, rows}
  end

  # The agents of the tickets still tidy their own records after the read of the setup.
  defp settled_rows do
    Koba.AgentFixture.wait_until(fn ->
      now = rows()
      receive(do: (:never -> :ok), after: (200 -> now == rows()))
    end)

    rows = rows()
    assert length(rows) >= 4
    rows
  end

  test "K29-AC15 other methods do nothing", %{good: good} do
    before = settled_rows()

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

    # The addresses that act permit only POST.
    for method <- [:get, :put, :patch, :delete, :options, :head], address <- @acts do
      conn = good |> put_req_header("content-type", "application/json")
      conn = dispatch(conn, @endpoint, method, address, if(method != :get, do: "{}"))
      answer = body(conn, 405)
      if method != :head, do: assert(%{"error" => %{"code" => "only_post"}} = answer)
      assert get_resp_header(conn, "allow") == ["POST"]
    end

    assert actions() == []
    assert rows() == before
  end

  # A run that `stop` could end, and a question that `answer` could answer. Koba reads no tracker.
  defp acts! do
    tracker!([issue(1), issue(2), issue(3)])
    run = run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run)
    [question] = Koba.Work.Questions.open(run)

    [
      {"/api/tickets/example/repo/2/start", %{"message" => "SECRET-WORDS"}},
      {"/api/tickets/example/repo/3/start", %{}},
      {"/api/tickets/example/repo/1/stop", %{}},
      {"/api/questions/#{question.id}/answer", %{"answer" => "CSV"}}
    ]
  end

  defp send_json(conn, address, body, type \\ "application/json") do
    conn = if type, do: put_req_header(conn, "content-type", type), else: conn
    post(conn, address, if(is_binary(body), do: body, else: Jason.encode!(body)))
  end

  test "K31-AC16 without access, nothing starts, stops, or changes", context do
    %{conn: conn, good: good} = context
    acts = acts!()
    before = settled_rows()

    for {address, body} <- acts do
      for conn <- [conn, with_key(conn, ""), with_key(conn, String.duplicate("a", 43))],
          do: assert(conn |> send_json(address, body) |> body(401) == @no_key)

      for conn <- [
            %{good | host: "example.test"},
            %{good | remote_ip: {100, 64, 0, 9}},
            put_req_header(good, "origin", "https://example.test"),
            put_req_header(good, "origin", "null"),
            put_req_header(good, "x-forwarded-for", "127.0.0.1"),
            put_req_header(good, "tailscale-user-login", "owner@example.test")
          ],
          do: assert(conn |> send_json(address, body) |> body(403) == @refused)
    end

    assert actions() == []
    assert rows() == before
    refute_received {:tracker, _}
  end

  test "K31-AC17 a wrong request changes nothing", %{good: good} do
    acts = acts!()
    before = settled_rows()

    for {address, body} <- acts do
      for type <- [
            "text/plain",
            "application/x-www-form-urlencoded",
            "multipart/form-data; boundary=a",
            "application/vnd.api+json",
            "application/json; charset=utf-16",
            "json"
          ] do
        assert %{"error" => %{"code" => "wrong_type"}} =
                 good |> send_json(address, body, type) |> body(415)
      end

      long = Jason.encode!(%{"message" => String.duplicate("a", 16_000)})
      assert %{"error" => %{"code" => "too_long"}} = good |> send_json(address, long) |> body(413)

      for wrong <- ["", "[]", "null", "\"a\"", "{", "{} {}", <<123, 255, 125>>, ~s({"none": 1})] do
        assert %{"error" => %{"code" => "wrong_body"}} =
                 good |> send_json(address, wrong) |> body(400)
      end
    end

    start = "/api/tickets/example/repo/2/start"

    for wrong <- [
          %{kind: "none"},
          %{place: "mini"},
          %{step: 0},
          %{step: "7"},
          %{message: ""},
          %{may_push: true},
          %{server: "mini"}
        ],
        do: good |> send_json(start, wrong) |> body(400)

    # The adapter of the tests cannot send a body without a type.
    conn = post(good, start)
    assert %{"error" => %{"code" => "wrong_type"}} = body(conn, 415)

    {answer, _} = List.last(acts)
    for wrong <- [%{}, %{answer: " "}], do: good |> send_json(answer, wrong) |> body(400)

    # An address that acts takes nothing from the query.
    good |> send_json(answer <> "?answer=CSV", %{}) |> body(400)

    assert actions() == []
    assert rows() == before
    refute_received {:tracker, _}
  end

  test "K31-AC17 the size counts bytes, and exactly 16,000 are good", %{good: good} do
    body = fn size -> String.pad_trailing("{}", size) end
    address = "/api/tickets/example/repo/1/stop"
    assert %{"error" => _} = good |> send_json(address, body.(16_000)) |> body(409)
    assert %{"error" => _} = good |> send_json(address, body.(16_001)) |> body(413)
  end

  test "K31-AC10 K31-AC6 each error has its status", %{good: good} do
    ask = fn address, body, status ->
      %{"error" => error} = good |> send_json(address, body) |> body(status)
      assert Map.keys(error) == ["code", "text"]
      error["code"]
    end

    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    start_supervised!({Koba.Work.Server, tick: nil})
    assert ask.("/api/tickets/example/repo/1/stop", %{}, 409) == "no_run"
    assert ask.("/api/tickets/example/none/1/start", %{}, 404) == "not_found"
    assert ask.("/api/questions/99/answer", %{answer: "CSV"}, 404) == "unknown_question"
    assert ask.("/api/questions/%20/answer", %{answer: "CSV"}, 404) == "unknown_question"
    assert ask.("/api/tickets/example/repo/1%00/stop", %{}, 404) == "not_found"

    run = run!(1, [mode: "steps", state: "waits"], [{12, "program", "returned", []}])
    ask!(run, %{"reason" => "koba:control"})
    [question] = Koba.Work.Questions.open(run)
    address = "/api/questions/#{question.id}/answer"
    assert ask.(address, %{answer: "CSV"}, 409) == "only_page"
    assert Koba.Work.Questions.open(run) == [question]
  end

  test "K31-AC17 the key and the body are not in the log", %{key: key} do
    port = server!()
    level = Logger.level()
    on_exit(fn -> Logger.configure(level: level) end)

    ask = fn address, body ->
      Req.post!("http://localhost:#{port}#{address}",
        headers: [{"authorization", "Bearer " <> key}, {"content-type", "application/json"}],
        body: body,
        decode_body: false,
        retry: false
      )
    end

    log =
      capture_log(fn ->
        Logger.configure(level: :debug)
        start = "/api/tickets/example/repo/1/start"
        words = ~s({"message": "SECRET-WORDS", "none": "SECRET-WORDS"})
        long = Jason.encode!(%{message: String.duplicate("SECRET-WORDS", 2_000)})
        broken = [ask.(start, words), ask.(start, "{SECRET-WORDS"), ask.(start, long)]
        assert Enum.map(broken, & &1.status) == [400, 400, 413]

        # Without its table, the action has an error, and its text can have the request.
        Repo.query!("ALTER TABLE work_questions RENAME TO gone")
        question = ask.("/api/questions/12345/answer", ~s({"answer": "SECRET-WORDS"}))
        assert question.status == 500
        assert Jason.decode!(question.body)["error"]["code"] == "error"
        for answer <- [question | broken], do: refute(inspect(answer) =~ ~r/SECRET|#{key}/)
        Logger.configure(level: level)
      end)

    # The name of the error and its place, without its text.
    assert log =~ "The API has an error: Ash.Error.Unknown"
    assert log =~ "lib/koba/api/act.ex"
    refute log =~ "SECRET"
    refute log =~ key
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
               good |> get("/api/tickets/example/repo/99") |> body(500)
    end)
  end

  test "K29-AC15 K33-AC4 a read asks nothing from GitHub, Linear, or Git", %{
    good: good,
    home: home
  } do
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

    for {name, input} <- [
          {"status", %{}},
          {"tickets", %{}},
          {"ticket", %{"repository" => "example/repo", "number" => 1}},
          {"questions", %{}}
        ] do
      params = %{"name" => name, "arguments" => %{"input" => input}}
      message = %{"jsonrpc" => "2.0", "id" => 1, "method" => "tools/call", "params" => params}

      assert %{"result" => %{"isError" => false}} =
               good |> send_json("/api/mcp", message) |> json_response(200)
    end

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

  test "K52-AC9 a wrong address of a page is an error without its value", %{good: good} do
    for query <- [
          "/none",
          "/home?SECRET=1",
          "/home?name=tickets",
          "/home?cycle=SECRET",
          "/home?cycle[]=all",
          "/home?offset=1",
          "/tickets?part=tickets&offset=-1",
          "/tickets?repository=%20",
          "/tickets?repository=%00",
          "/log?item=SECRET",
          "/task",
          "?cycle=all"
        ] do
      answer = good |> get("/api/pages" <> query) |> body(400)
      assert answer["error"]["code"] == "wrong_address"
      refute inspect(answer) =~ "SECRET"
    end

    assert actions() == []

    assert %{"error" => %{"code" => "not_found"}} =
             good |> get("/api/pages/log?item=99") |> body(404)

    assert %{"error" => %{"code" => "no_address"}} = good |> get("/api/pages/home/x") |> body(404)

    assert %{"error" => %{"code" => "only_get"}} =
             good |> post("/api/pages/home", %{}) |> body(405)
  end
end
