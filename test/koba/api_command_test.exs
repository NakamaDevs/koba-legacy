defmodule Koba.ApiCommandTest do
  @moduledoc "The command `bin/koba`. See `docs/specs/k29-use-koba-from-outside.md`."
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture
  import Plug.Conn

  setup do
    start_supervised!(Koba.Jido)
    {home, key} = key!()
    %{home: home, key: key}
  end

  defp koba!(context, port, arguments) do
    assert {output, "", 0} = koba(context.home, port, arguments)
    output
  end

  defp answer(status, text),
    do: fn conn ->
      conn |> put_resp_content_type("application/json") |> send_resp(status, text)
    end

  test "K29-AC16 koba status shows the question and the agent", context do
    observe!([issue(1), issue(2), issue(3, board_status: "Awaiting decision")])
    observe!("example/quiet", [issue(4)])
    ask!(run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", []}]))
    run!(2, step: 9)

    text = koba!(context, server!(), ["status"])
    assert text =~ "Koba #{Application.spec(:koba, :vsn)}"
    assert text =~ ~r/^Questions \(1\)$/m
    assert text =~ "example/repo#1"
    assert text =~ "Which format does the export use?"
    assert text =~ ~r/^Tickets that wait for you \(2\)$/m
    assert text =~ ~r/example\/repo#3 .*\n +waiting answer, step 4, Questions$/m
    assert text =~ ~r/^Agents that work \(1\)$/m
    assert text =~ ~r/example\/repo#2 .*\n +step 9, Local checks$/m
    assert text =~ ~r/example\/repo +3 open, 1 started, 2 for you/
    refute text =~ "example/quiet"
  end

  test "K29-AC16 koba status without work", context do
    text = koba!(context, server!(), ["status"])
    assert text =~ "No question is open."
    assert text =~ "No agent works."
  end

  test "K29-AC17 koba show for GitHub and Linear", context do
    observe!([issue(7)])
    observe!("example/linear", [issue("APP-7", board_status: "In review")])

    run =
      run!(7, [mode: "steps", step: 7, cost: 1.75], [
        {3, "claude", "failed", [worked: 300, cost: 0.5]},
        {3, "claude", "done", said("Two criteria.") ++ [worked: 400, cost: 0.75]},
        {7, "claude", "working", [worked: 3700, cost: 0.5]}
      ])

    decide!(run, 3, "Use CSV", "The users have CSV files")
    ask!(run, %{"needed_step" => 8})

    port = server!()
    text = koba!(context, port, ["show", "example/repo#7"])
    assert text =~ "example/repo#7  Synthetic 7"
    assert text =~ ~r/^State: +building, waits for the agent/m
    assert text =~ ~r/^Step: +7 of 20, Tests and code/m
    assert text =~ ~r/^Run: +working, .*\$1\.75/m
    assert text =~ "Which format does the export use?"
    assert text =~ "Koba needs the answer before step 8"
    assert text =~ ~r/^ +3 Requirements and spec: done, 2 tries, 11 min 40 s, \$1\.25$/m
    assert text =~ "Two criteria."
    assert text =~ "Decision: Use CSV"
    assert text =~ "Reason: The users have CSV files"
    assert text =~ ~r/^ +7 Tests and code: working, 1 h 1 min, \$0\.50$/m
    refute text =~ "Local checks"

    text = koba!(context, port, ["show", "example/linear#APP-7"])
    assert text =~ "example/linear#APP-7  Synthetic APP-7"
    assert text =~ ~r/^Step: +10 of 20, Review/m
    assert text =~ "No agent worked on this ticket."
  end

  test "K29-AC5 koba show has the state and the step of the API", context do
    observe!(for number <- 1..6, do: issue(number, board_status: "In Progress"))
    run!(2)
    ask!(run!(3, [state: "waits", mode: "steps", step: 4], [{4, "claude", "done", []}]))
    run!(4, state: "failed", step: 9)
    run!(5, state: "waits", step: 20)
    run!(6, state: "waits", step: 11)
    observe!(for number <- 1..5, do: issue(number, board_status: "In Progress"))
    close!(6)
    port = server!()

    lines =
      for number <- 1..6 do
        text = koba!(context, port, ["show", "example/repo##{number}"])
        [_, state] = Regex.run(~r/^State: +([a-z ]+)/m, text)
        [_, step] = Regex.run(~r/^Step: +(\d+) of 20/m, text)

        api = koba!(context, port, ["show", "example/repo##{number}", "--json"])
        api = Jason.decode!(api)
        assert state == String.replace(api["state"], "_", " ")
        assert step == to_string(api["step"]["number"])
        {state, step}
      end

    # The same list as in the test of the page.
    assert lines == [
             {"unknown", "6"},
             {"building", "7"},
             {"waiting answer", "4"},
             {"building", "9"},
             {"done", "20"},
             {"done", "20"}
           ]
  end

  test "K29-AC18 --json gives exactly the answer of the API", context do
    observe!([issue(1, title: "Größe \u{1F600} \e[31m")])
    # The time of an answer must not change between two requests.
    port = server!()

    for {arguments, address} <- [
          {["status", "--json"], "/api/status"},
          {["--json", "status"], "/api/status"},
          {["show", "example/repo#1", "--json"], "/api/tickets/example/repo/1"}
        ] do
      url = "http://127.0.0.1:#{port}#{address}"
      headers = [{"authorization", "Bearer " <> context.key}]

      assert koba!(context, port, arguments) ==
               Req.get!(url, headers: headers, decode_body: false).body
    end
  end

  test "K29-AC19 each error has its exit status", context do
    observe!([issue(1)])
    port = server!()

    failed = fn arguments, port, status, text ->
      assert {"", errors, ^status} = koba(context.home, port, arguments)
      assert errors =~ text
      refute errors =~ context.key
    end

    for arguments <- [
          [],
          ["none"],
          ["status", "more"],
          ["show"],
          ["show", "example/repo"],
          ["show", "repo#1"],
          ["show", "example/repo#1", "example/repo#2"],
          ["show", "example/repo#1/2"],
          ["status", "--none"]
        ],
        do: failed.(arguments, port, 2, "Usage:")

    for wrong <- [" ", "0", "65536", "80a", "127.0.0.1:80", "1@example.test"],
        do: failed.(["status"], wrong, 2, "KOBA_PORT")

    # A port that was free a moment ago.
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, free} = :inet.port(socket)
    :gen_tcp.close(socket)
    failed.(["status"], free, 3, "does not answer")

    failed.(["show", "example/repo#99"], port, 4, "does not know")
    failed.(["show", "example/repo#99", "--json"], port, 4, "does not know")

    for text <- ["<html>", "", "[]", "{}", ~s({"repositories": 1})],
        do: failed.(["status"], server!(answer(200, text)), 1, "Koba")

    failed.(["status", "--json"], server!(answer(200, "<html>")), 1, "not JSON")
    # Another program on this port.
    failed.(["show", "example/repo#1"], server!(answer(404, "Not found")), 1, "404")
    failed.(["status"], server!(answer(500, "{}")), 1, "500")

    # The key of another Koba. The server reads its own file.
    other = Path.join(context.home, "other")
    File.mkdir_p!(Path.join(other, ".koba"))
    File.write!(Path.join(other, ".koba/api-key"), String.duplicate("a", 43))
    assert {"", errors, 5} = koba(other, port, ["status"])
    assert errors =~ "refused"

    file = Path.join(context.home, ".koba/api-key")
    File.chmod!(file, 0o644)

    capture_log(fn -> failed.(["status"], port, 5, "refused") end)

    File.write!(file, "wrong\r\nHost: example.test")
    failed.(["status"], port, 5, "key")
    File.rm!(file)
    failed.(["status"], port, 5, "key")
  end

  test "K29-AC19 the help is no error", context do
    assert koba!(context, 1, ["--help"]) =~ "Usage:"
  end

  test "K29-AC20 a proxy and a redirect do not get the key", context do
    test = self()

    other =
      server!(fn conn ->
        send(test, {:other, get_req_header(conn, "authorization")})
        send_resp(conn, 200, "{}")
      end)

    proxy = "http://127.0.0.1:#{other}"

    environment =
      for name <- ~w(http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY),
          do: {name, proxy}

    assert {output, "", 0} = koba(context.home, server!(), ["status"], environment)
    assert output =~ "Koba"
    refute_received {:other, _}

    for status <- [301, 302, 307, 308] do
      redirect =
        server!(fn conn ->
          send(test, :first)
          conn |> put_resp_header("location", proxy <> "/api/status") |> send_resp(status, "")
        end)

      assert {"", errors, 1} = koba(context.home, redirect, ["status"], environment)
      assert errors =~ to_string(status)
      refute errors =~ context.key
      assert_received :first
      refute_received {:other, _}
    end
  end

  test "K29-AC20 the arguments of the programs do not have the key", context do
    test = self()

    port =
      server!(fn conn ->
        # The command waits for this answer.
        {programs, 0} = System.cmd("ps", ["-axww", "-o", "args="])
        send(test, {:programs, programs, get_req_header(conn, "authorization")})
        send_resp(conn, 500, "")
      end)

    koba(context.home, port, ["status"])
    assert_received {:programs, programs, ["Bearer " <> key]}
    assert key == context.key
    assert programs =~ "bin/koba status"
    refute programs =~ key
  end

  test "K29-AC21 the text has no control characters from outside", context do
    bad = "\e]0;title\a\e[31mred\e[0m \u009b2J\r\b\u202Eleft\u2066\u200F\nState: done"
    observe!([issue(1, title: "Title " <> bad)])
    run = run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", said("Said " <> bad)}])
    decide!(run, 7, "Text " <> bad, "Because " <> bad)
    ask!(run, %{"question" => "Which " <> bad, "waits" => bad})
    port = server!()

    for arguments <- [["show", "example/repo#1"], ["status"]] do
      text = koba!(context, port, arguments)
      assert text =~ "Title"

      refute text =~
               ~r/[\x00-\x09\x0b-\x1f\x7f-\x{9f}\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]/u

      # A line break cannot make a false line.
      refute text =~ ~r/^State: done/m
    end
  end

  test "K29-AC21 a late answer and a wrong one print no warning of Perl", context do
    log =
      capture_log(fn ->
        port = server!(answer(200, ~s({"version": "\\ud800", "repositories": []})))
        assert {_, errors, 1} = koba(context.home, port, ["status"])
        refute errors =~ " line "
      end)

    assert log == ""
  end
end
