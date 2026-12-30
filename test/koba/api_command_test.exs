defmodule Koba.ApiCommandTest do
  @moduledoc """
  The command `bin/koba`. See `docs/specs/k29-use-koba-from-outside.md` and
  `docs/specs/k31-act-from-outside.md`.
  """
  use KobaWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Koba.ApiFixture
  import Plug.Conn

  alias Koba.{AgentFixture, Repo, Work}
  alias Koba.Work.{Attempts, Questions}

  @ticket "example/repo#1"
  @quick [{"KOBA_WAIT_EVERY", "0.05"}, {"KOBA_WAIT_LIMIT", "20"}]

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
    assert text =~ ~r/example\/repo#3 .*\n +Needs your answer, step 4, Questions$/m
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
        {3, "claude", "failed",
         [worked: 300, cost: 0.5, payment: "subscription", tokens_in: 900, tokens_out: 100]},
        {3, "claude", "done",
         said("Two criteria.") ++
           [worked: 400, cost: 0.75, payment: "subscription", tokens_in: 180, tokens_out: 20]},
        {7, "claude", "working", [worked: 3700, cost: 0.5]}
      ])

    decide!(run, 3, "Use CSV", "The users have CSV files")
    ask!(run, %{"needed_step" => 8})

    port = server!()
    text = koba!(context, port, ["show", "example/repo#7"])
    assert text =~ "example/repo#7  Synthetic 7"
    assert text =~ ~r/^State: +Building, waits for the agent/m
    assert text =~ ~r/^Step: +7 of 20, Tests and code/m
    # The ticket says its workspace, also in the answer of the API (#122).
    [_, workspace] = Regex.run(~r/^Workspace: (ws-[0-9a-f]{24})$/m, text)
    api = Jason.decode!(koba!(context, port, ["show", "example/repo#7", "--json"]))
    assert api["workspace_id"] == workspace

    # A subscription shows tokens and no money. Without a record of what pays, the price of the API shows (#168).
    assert text =~
             ~r/^Run: +working, .*, 1200 tokens, a subscription pays \+ \$0\.50 at API prices, what pays: not known$/m

    refute text =~ "$1.75"
    assert text =~ "Which format does the export use?"
    assert text =~ "Koba needs the answer before step 8"

    assert text =~
             ~r/^ +3 Requirements and spec: done, 2 tries, 11 min 40 s, 1200 tokens, a subscription pays$/m

    assert text =~ "Two criteria."
    assert text =~ "Decision: Use CSV"
    assert text =~ "Reason: The users have CSV files"

    assert text =~
             ~r/^ +7 Tests and code: working, 1 h 1 min, \$0\.50 at API prices, what pays: not known$/m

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
        [_, state] = Regex.run(~r/^State: +(run ended, ticket open|[A-Za-z ]+)/m, text)
        [_, step] = Regex.run(~r/^Step: +(\d+) of 20/m, text)

        api = koba!(context, port, ["show", "example/repo##{number}", "--json"])
        api = Jason.decode!(api)

        # The command has the words of the pages, and the name of the state stays for programs (#75).
        assert state == api["text"]
        assert step == to_string(api["step"]["number"])
        {state, step}
      end

    # The same list as in the test of the page.
    assert lines == [
             {"No recent result", "6"},
             {"Building", "7"},
             {"Needs your answer", "4"},
             {"Building", "9"},
             {"run ended, ticket open", "20"},
             {"Done", "20"}
           ]
  end

  test "K75 koba status and koba show have the words of the pages for a ticket to test",
       context do
    observe!([issue(8, board_status: "Manual testing")])
    port = server!()

    text = koba!(context, port, ["show", "example/repo#8"])
    assert text =~ ~r/^State: +Ready for you to test/m
    refute text =~ "accepting"

    text = koba!(context, port, ["status"])
    assert text =~ ~r/example\/repo#8 .*\n +Ready for you to test, /m
    refute text =~ "accepting"

    api = Jason.decode!(koba!(context, port, ["show", "example/repo#8", "--json"]))
    assert %{"state" => "accepting", "text" => "Ready for you to test"} = api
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

    failed.(["status"], quiet_port!(), 3, "does not answer")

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

  # A place for real runs, with a false Claude and a false Rex. The home folder of this place gets a key.
  defp agents!(context, hold \\ true) do
    root = AgentFixture.agents!()
    if hold, do: File.write!(Path.join(root, "hold"), "")
    on_exit(fn -> File.rm_rf(Path.join(root, "hold")) end)
    tracker!([issue(1), issue(2)])
    start_supervised!(Koba.Observer.One)
    observe!([issue(1), issue(2)])
    :ok = Koba.Api.Key.create()
    Map.merge(context, %{root: root, home: Work.home()})
  end

  # Rex takes the first tab and says nothing more, so no process of Koba works in the background.
  defp quiet!(context) do
    File.write!(Path.join(context.root, "silent"), "")
    Work.save_setting(place: "rex", server: nil, folders: %{})
    context
  end

  # A server that tells the test about each request.
  defp told!(id \\ :told, port \\ 0) do
    test = self()

    server!(
      fn conn ->
        conn = KobaWeb.Endpoint.call(conn, [])
        send(test, :looked)
        conn
      end,
      id,
      port
    )
  end

  defp later(context, port, arguments, environment \\ @quick),
    do: Task.async(fn -> koba(context.home, port, arguments, environment) end)

  # Two more looks, so that the second one began after this call.
  defp looks! do
    forget()
    for _ <- 1..2, do: assert_receive(:looked, 5_000)
  end

  defp forget do
    receive do
      :looked -> forget()
    after
      0 -> :ok
    end
  end

  test "K31-AC1 koba start starts the same run as the button", context do
    context = context |> agents!() |> quiet!()
    port = server!()
    {:ok, ticket} = Koba.Board.ticket("example/repo", 1)
    {:ok, button} = Work.start_steps(ticket, Work.form())
    # Git can fail when two runs make a worktree in one clone at the same time.
    button = settled(button.id)

    text = koba!(context, port, ["start", "example/repo#2"])
    assert text =~ "Koba started a run"
    assert text =~ "koba wait 'example/repo#2'"

    same = &Map.take(&1, [:mode, :place, :server, :step, :prompt, :may_push, :parts])
    [api] = Work.runs("example/repo", 2)
    assert same.(button) == same.(settled(api.id))
  end

  test "K31-AC1 each value of koba start goes to Koba as it is", context do
    test = self()

    port =
      server!(fn conn ->
        {:ok, body, conn} = read_body(conn)
        type = get_req_header(conn, "content-type")
        send(test, {:asked, conn.method, conn.request_path, type, Jason.decode!(body)})
        answer = %{started: true, run: %{state: "starting", step: 7, cost: 0.0}}
        conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(answer))
      end)

    values = ~w(--kind fix --place rex --step 7 --message)
    # A value can look like an option.
    for message <- ["Größe \u{1F600}\n'x' $HOME", "--json", "--help"] do
      koba!(context, port, ["start", "example/repo#APP-1"] ++ values ++ [message])

      assert_received {:asked, "POST", "/api/tickets/example/repo/APP-1/start",
                       ["application/json"], body}

      assert body == %{"kind" => "fix", "place" => "rex", "step" => 7, "message" => message}
    end

    koba!(context, port, ["start", @ticket])
    assert_received {:asked, "POST", _, _, body}
    assert body == %{}
  end

  test "K31-AC2 K31-AC10 a second start gives the active run, and stop ends it", context do
    context = context |> agents!() |> quiet!()
    port = server!()

    [first, second] =
      [later(context, port, ["start", @ticket]), later(context, port, ["start", @ticket])]
      |> Task.await_many(30_000)

    assert {_, "", 0} = first
    assert {_, "", 0} = second
    texts = Enum.sort([elem(first, 0), elem(second, 0)])
    assert [active, new] = Enum.sort_by(texts, &(&1 =~ "Koba started a run"))
    assert active =~ "had no effect"
    assert new =~ "Koba started a run"
    assert [run] = Work.runs("example/repo", 1)
    settled(run.id)

    text = koba!(context, port, ["start", @ticket, "--step", "9"])
    assert text =~ "started nothing"
    assert text =~ ~r/^Run: +working|starting/m

    assert koba!(context, port, ["stop", @ticket]) =~ "Koba stopped the run"
    assert {"", errors, 9} = koba(context.home, port, ["stop", @ticket])
    assert errors =~ "no active run"
    assert Work.get(run.id).state == "stopped"
    assert File.dir?(Path.join([context.root, "workspace/repo", run.folder]))
  end

  test "K31-AC4 a start that Koba does not do", context do
    context = agents!(context)
    observe!("example/other", [issue(1)])
    tracker!([issue(1)])
    observe!([issue(1)])
    close!(2)
    port = server!()

    failed = fn ticket, status, text ->
      assert {"", errors, ^status} = koba(context.home, port, ["start", ticket])
      assert errors =~ text
    end

    failed.("example/repo#99", 4, "does not know")
    failed.("example/repo#99", 10, "seconds")
    failed.("example/none#1", 4, "does not know")
    failed.("example/repo#2", 10, "closed")
    tracker!(fn _ -> {:error, "no network"} end)
    capture_log(fn -> failed.("example/other#7", 10, "could not read") end)
    assert Work.runs("example/repo", 2) == []
  end

  test "K31-AC9 which question koba answer answers", context do
    context = agents!(context)
    observe!([issue(1), issue(2), issue(3)])
    ended = [mode: "steps", state: "failed", finished_at: ~U[2026-12-26 11:00:00Z]]
    run = run!(1, ended, [{7, "claude", "done", []}])

    questions =
      for {text, reason} <- [
            {"First?", "product_choice"},
            {"Second?", "product_choice"},
            {"Permit it?", "koba:control"}
          ],
          do: Map.merge(AgentFixture.question(), %{"question" => text, "reason" => reason})

    Questions.ask(run, List.last(Attempts.list(run)), questions)
    other = run!(2, ended, [{7, "claude", "done", []}])
    ask!(other, %{"reason" => "koba:evidence"})
    [foreign] = Questions.open(other)
    [first, second, control] = Questions.open(run)
    port = server!()

    answer = fn ticket, arguments, status ->
      {output, errors, found} = koba(context.home, port, ["answer", ticket | arguments])
      assert found == status, errors
      output <> errors
    end

    text = answer.(@ticket, ["CSV"], 2)
    assert text =~ "--question #{first.id}"
    assert text =~ "--question #{second.id}"
    refute text =~ "Permit it?"
    assert answer.(@ticket, ["CSV", "--question", "#{foreign.id}"], 2) =~ "ID"
    assert answer.(@ticket, ["CSV", "--question", "x/../y"], 2) =~ "ID"
    assert length(Questions.open(run)) == 3

    assert answer.(@ticket, ["Größe XML", "--question", "#{first.id}"], 0) =~ "#{first.id}"
    assert answer.(@ticket, ["JSON", "--question", "#{first.id}"], 10) =~ "closed"

    # Only one is left that the API can answer.
    assert answer.(@ticket, ["CSV"], 0) =~ "#{second.id}"
    assert answer.(@ticket, ["Do it"], 10) =~ "only the page"
    assert answer.(@ticket, ["Do it", "--question", "#{control.id}"], 10) =~ "Only the owner"
    assert answer.("example/repo#3", ["CSV"], 10) =~ "no open question"
    assert answer.("example/repo#9", ["CSV"], 4) =~ "does not know"

    assert [%{answer: "Größe XML", closed_by: "api"}, %{answer: "CSV"}, %{state: "open"}] =
             Questions.all(run)

    text = koba!(context, port, ["show", "example/repo#2"])
    assert text =~ "Only the page of the ticket can answer this."
    refute text =~ "--question"
  end

  test "K31-AC11 koba wait ends with the state of the run", context do
    ends = [
      {[state: "waits", step: 20, left_open: []], 6},
      {[state: "failed"], 7},
      {:ask, 8},
      {[state: "waits", step: 15], 8},
      {[state: "waits"], 8},
      {[state: "stopped"], 9},
      {[state: "interrupted"], 9},
      {[state: "ended"], 9},
      {[state: "waits", step: 20], 11}
    ]

    observe!(for number <- 1..10, do: issue(number))
    port = told!()

    commands =
      for {{change, status}, number} <- Enum.with_index(ends, 1) do
        run = run!(number, [mode: "steps"], [{7, "claude", "done", []}])
        {later(context, port, ["wait", "example/repo##{number}"]), run, change, status}
      end

    for _ <- 1..33, do: assert_receive(:looked, 5_000)
    for {command, _, _, _} <- commands, do: refute(Task.yield(command, 0))

    for {_, run, change, _} <- commands do
      if change == :ask do
        ask!(run)
        Work.update(run, state: "waits")
      else
        Work.update(run, change)
      end
    end

    for {command, _, change, status} <- commands do
      assert {output, errors, ^status} = Task.await(command, 20_000)
      assert output =~ ~r/^Run: /m
      assert errors =~ "step 7, Tests and code"
      if change == :ask, do: assert(output =~ "Which format does the export use?")
      if status == 11, do: assert(output =~ ~r/^ +Open: The criteria of the ticket$/m)
    end

    assert {"", errors, 9} = koba(context.home, port, ["wait", "example/repo#10"], @quick)
    assert errors =~ "no agent"
  end

  test "K31-AC12 koba wait goes on for a limit, a review, and a later question", context do
    observe!([issue(1)])
    run = run!(1, [mode: "steps"], [{10, "claude", "working", []}])
    ask!(run, %{"needed_step" => 16})
    port = told!()
    command = later(context, port, ["wait", @ticket])
    looks!()

    for change <- [
          [message: "Claude is at its limit until 14:00"],
          [message: "Koba waits for the review of another person", step: 14]
        ] do
      Work.update(Work.get(run.id), change)
      looks!()
      refute Task.yield(command, 0)
    end

    # The question is still open, so the run needs a person.
    Work.update(Work.get(run.id), state: "failed")
    assert {_, errors, 8} = Task.await(command, 20_000)
    # Each new step is there one time.
    assert length(Regex.scan(~r/^step 14, /m, errors)) == 1
  end

  test "K31-AC13 a restart of Koba does not end koba wait", context do
    observe!([issue(1)])
    run = run!(1, mode: "steps")
    port = told!(:told, quiet_port!())
    command = later(context, port, ["wait", @ticket])
    looks!()

    # Nothing is on the port, then errors come, and then text of another program.
    :ok = stop_supervised(:told)
    refute Task.yield(command, 300)
    test = self()

    for {status, text} <- [{500, "{}"}, {503, ~s({"error": {}})}, {200, "<html>"}, {404, "No"}] do
      server!(
        fn conn ->
          send(test, :looked)
          answer(status, text).(conn)
        end,
        :broken,
        port
      )

      looks!()
      refute Task.yield(command, 0)
      :ok = stop_supervised(:broken)
    end

    told!(:again, port)
    looks!()
    refute Task.yield(command, 0)
    Work.update(run, state: "waits", step: 20, left_open: [])
    assert {output, errors, 6} = Task.await(command, 20_000)
    assert output =~ ~r/^Run: /m
    assert errors =~ "does not answer now"
  end

  test "K31-AC13 koba wait ends at its limit, and at once without the first answer", context do
    observe!([issue(1)])
    run!(1, mode: "steps")
    port = told!(:told, quiet_port!())
    short = [{"KOBA_WAIT_EVERY", "0.05"}, {"KOBA_WAIT_LIMIT", "0.5"}]
    command = later(context, port, ["wait", @ticket], short)
    looks!()
    :ok = stop_supervised(:told)
    assert {"", errors, 3} = Task.await(command, 20_000)
    assert errors =~ "did not answer"

    # The usual limit is ten minutes, and this does not wait for it.
    assert {"", errors, 3} = koba(context.home, port, ["wait", @ticket])
    assert errors =~ "Is it started?"

    for {name, value} <- [{"KOBA_WAIT_EVERY", "0"}, {"KOBA_WAIT_LIMIT", "soon"}] do
      assert {"", errors, 2} = koba(context.home, port, ["wait", @ticket], [{name, value}])
      assert errors =~ name
    end
  end

  test "K31-AC14 koba wait directly after koba answer", context do
    context = agents!(context, false)
    question = Map.merge(AgentFixture.question(), %{"reason" => "product_choice"})
    question = Map.put(question, "needed_step", 4)
    handoff = %{result: "done", summary: "Good.", questions: [question]}
    File.write!(Path.join(context.root, "handoff.3"), Jason.encode!(handoff))
    port = told!()

    koba!(context, port, ["start", @ticket, "--place", "headless", "--step", "3"])
    assert {output, _, 8} = koba(context.home, port, ["wait", @ticket], @quick)
    assert output =~ "Which format does the export use?"
    [run] = Work.runs("example/repo", 1)
    assert Attempts.open(Attempts.list(run)) == nil

    File.write!(Path.join(context.root, "hold"), "")
    assert koba!(context, port, ["answer", @ticket, "CSV"]) =~ "has the answer"
    command = later(context, port, ["wait", @ticket])
    for _ <- 1..3, do: looks!()
    refute Task.yield(command, 0)

    koba!(context, port, ["stop", @ticket])
    assert {_, _, 9} = Task.await(command, 20_000)
  end

  test "K31-AC15 koba wait follows only the run that it saw first", context do
    observe!([issue(1)])
    run = run!(1, mode: "steps")
    port = told!()
    command = later(context, port, ["wait", @ticket])
    looks!()

    {:ok, _} =
      Koba.Repo.transaction(fn ->
        Work.update(run, state: "stopped", finished_at: ~U[2026-12-26 11:00:00Z])
        run!(1, mode: "steps", started_at: ~U[2026-12-26 11:00:01Z])
      end)

    assert {_, errors, 9} = Task.await(command, 20_000)
    assert errors =~ "another run"
  end

  test "K31-AC21 --json gives only the last answer of the API", context do
    answers = %{
      "start" => ~s({"started": true, "run": {"id": "a", "phase": "works"}}),
      "stop" => ~s({"run": {"id": "a"},  "more": 1}),
      "answer" => ~s({"question": 5, "run": {"id": "a"}})
    }

    done = ~s({"run": {"id": "a", "phase": "done"}, "step": null, "questions": []})
    ticket = ~s({"questions": [{"id": 5, "only_page": false}], "closed_questions": []})

    port =
      server!(fn conn ->
        text = if conn.method == "GET", do: ticket, else: answers[List.last(conn.path_info)]
        answer(200, text).(conn)
      end)

    for arguments <- [["start", @ticket], ["stop", @ticket], ["answer", @ticket, "CSV"]],
        do: assert(koba!(context, port, arguments ++ ["--json"]) == answers[hd(arguments)])

    assert {^done, errors, 6} =
             koba(context.home, server!(answer(200, done)), ["wait", @ticket, "--json"])

    refute errors =~ "{"
  end

  test "K31-AC21 each error of an action has its exit status", context do
    for {status, code, exit} <- [
          {400, "wrong_body", 2},
          {413, "too_long", 2},
          {415, "wrong_type", 2},
          {401, "no_key", 5},
          {403, "refused", 5},
          {404, "not_found", 4},
          {409, "no_run", 9},
          {409, "only_page", 10},
          {409, "new_code", 10},
          {500, "error", 1}
        ] do
      text = Jason.encode!(%{error: %{code: code, text: "Because \e[31mof this."}})
      port = server!(answer(status, text))
      assert {"", errors, ^exit} = koba(context.home, port, ["start", @ticket, "--json"])
      refute errors =~ "\e"
      if exit in [2, 4, 9, 10], do: assert(errors =~ "of this.")
    end

    # Another program on this port.
    for {status, text} <- [{404, "Not found"}, {200, "<html>"}, {409, "[]"}] do
      assert {"", _, 1} =
               koba(context.home, server!(answer(status, text)), ["stop", @ticket])
    end

    text = Jason.encode!(%{error: %{code: "unknown_question", text: "Koba does not know it."}})
    ticket = ~s({"questions": [{"id": 5, "only_page": false}], "closed_questions": []})

    port =
      server!(fn conn ->
        if conn.method == "GET",
          do: answer(200, ticket).(conn),
          else: answer(404, text).(conn)
      end)

    assert {"", _, 10} = koba(context.home, port, ["answer", @ticket, "CSV"])
  end

  test "K31-AC21 an action without an answer is not sent again", context do
    test = self()

    port =
      server!(fn conn ->
        send(test, :sent)
        # The connection ends without an answer.
        Process.exit(self(), :kill)
        conn
      end)

    capture_log(fn ->
      assert {"", errors, 3} = koba(context.home, port, ["stop", @ticket])
      assert errors =~ "can be done"
      assert errors =~ "koba show 'example/repo#1'"
    end)

    assert_received :sent
    refute_received :sent
  end

  test "K31-AC21 wrong arguments change nothing", context do
    test = self()

    port =
      server!(fn conn ->
        send(test, :asked)
        send_resp(conn, 500, "")
      end)

    for arguments <- [
          ["start"],
          ["start", "example/repo"],
          ["start", @ticket, "more"],
          ["start", @ticket, "--step"],
          ["start", @ticket, "--step", "x"],
          ["start", @ticket, "--step", "7", "--step", "8"],
          ["start", @ticket, "--question", "1"],
          ["start", @ticket, "--server", "mini"],
          ["stop", @ticket, "--kind", "fix"],
          ["wait"],
          ["answer", @ticket],
          ["answer", @ticket, "Do", "it"],
          ["show", @ticket, "--kind", "fix"]
        ] do
      assert {"", errors, 2} = koba(context.home, port, arguments)
      assert errors =~ "Usage:"
    end

    assert {"", errors, 2} = koba(context.home, port, ["start", @ticket, "--message", <<255>>])
    assert errors =~ "UTF-8"
    refute_received :asked
  end

  test "K31-AC21 the help names each command and each exit status", context do
    text = koba!(context, 1, ["--help"])
    for name <- ~w(status show start wait stop answer), do: assert(text =~ "  koba #{name} ")
    for status <- 0..10, do: assert(text =~ ~r/\b#{status} [A-Za-z]/)
    for name <- ~w(PORT WAIT_EVERY WAIT_LIMIT), do: assert(text =~ "KOBA_#{name}")
  end

  defp failed_check! do
    run = Koba.Tasks.open("read-tickets", "schedule")
    now = DateTime.utc_now()

    Repo.insert!(%Koba.Tasks.Span{
      run_id: run.id,
      kind: "check",
      name: "verify",
      subject: "example/repo verify",
      state: "failed",
      log: "12 tests\n1 failure \e[31m",
      active_at: now,
      started_at: now,
      finished_at: now
    })

    Koba.Tasks.close(run.id, "failed", "It failed")
    run
  end

  test "K52-AC10 koba errors and koba page show what the API gives", context do
    observe!([issue(1, title: "Synthetic \e]0;title"), issue(2)])
    run = failed_check!()
    port = server!()
    text = koba!(context, port, ["errors"])
    assert text =~ "1 open, 0 closed"
    assert text =~ "verify  example/repo"
    assert text =~ ~r/the last one \d{4}-\d\d-\d\d \d\d:\d\d UTC/
    assert text =~ "    1 failure"
    assert text =~ "run #{run.id}. The full log: koba page log --item "
    assert koba!(context, port, ["errors", "--repository", "example/other"]) =~ "0 open"

    [_, item] = Regex.run(~r/--item (\d+)/, text)
    assert koba!(context, port, ["page", "log", "--item", item]) =~ "12 tests"

    names = koba!(context, port, ["page"])
    for name <- Koba.Api.Pages.names(), do: assert(names =~ "name: #{name}\n")

    for name <- ~w(home tickets tasks errors) do
      text = koba!(context, port, ["page", name])
      assert text != ""
      refute text =~ "\e"
      raw = koba!(context, port, ["page", name, "--json"])
      assert {200, answer} = ask(:get, "/api/pages/" <> name)
      assert Map.delete(Jason.decode!(raw), "now") == Map.delete(answer, "now")
    end

    text = koba!(context, port, ["page", "tickets", "--part", "tickets", "--offset", "1"])
    assert text =~ "number: 2"
    refute text =~ "/issues/1\n"

    for {arguments, status, words} <- [
          {["page", "none"], 2, "name must be one of"},
          {["page", "home", "--run", "1"], 2, "does not know"},
          {["page", "log", "--item", "99999"], 4, "does not know this ID"},
          {["page", "log", "--item", "x"], 2, "item"},
          {["page", "a", "b"], 2, "Usage"},
          {["errors", "--cycle", "all"], 2, "Usage"}
        ] do
      assert {"", errors, ^status} = koba(context.home, port, arguments)
      assert errors =~ words
    end
  end

  test "K55-AC23 koba show --now reads one ticket", context do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    start_supervised!(Koba.Observer.One)
    observe!([issue(1), issue(2)])
    tracker!([issue(1, title: "New title"), issue(9)])
    port = server!()

    assert koba!(context, port, ["show", @ticket]) =~ "Synthetic 1"
    refute_received {:tracker, _}
    text = koba!(context, port, ["show", @ticket, "--now"])
    assert text =~ "New title"
    assert text =~ ~r/^Read:  20\d\d-\d\d-\d\dT/m
    assert_received {:tracker, "example/repo"}

    # Directly after it, the state is there with the reason.
    text = koba!(context, port, ["show", "--now", @ticket])
    assert text =~ "New title"
    assert text =~ "The next read is possible in"
    refute_received {:tracker, _}

    # A ticket that Koba did not know, and one that does not exist.
    assert koba!(context, port, ["show", "example/repo#9", "--now"]) =~ "Synthetic 9"
    assert {"", errors, 4} = koba(context.home, port, ["show", "example/repo#8", "--now"])
    assert errors =~ "does not know"
    assert {"", errors, 10} = koba(context.home, port, ["show", "example/repo#8", "--now"])
    assert errors =~ "The next read is possible in"
    assert {"", _, 2} = koba(context.home, port, ["status", "--now"])

    # Only `true` is a value in the address.
    assert {400, %{"error" => %{"code" => "wrong_address"}}} =
             ask(:get, "/api/tickets/example/repo/1?now=yes")

    assert {200, %{"read_error" => "" <> _}} = ask(:get, "/api/tickets/example/repo/1?now=true")
    assert {404, _} = ask(:get, "/api/tickets/stranger/repo/1?now=true")
  end
end
