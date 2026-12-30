defmodule KobaWeb.OneStateLiveTest do
  @moduledoc "Each place shows the same state of a ticket. See `docs/specs/k90-one-true-state.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture
  import Phoenix.LiveViewTest

  alias Koba.{Observer, Repo, Work}
  alias Koba.Work.Scope

  @words "run ended, ticket open"
  @text """
  ## Criteria

  - The export has a header
  - The server answers after the release
  """
  @open [
    %{
      "id" => "T2",
      "text" => "The server answers after the release",
      "reason" => "It needs the released system, and step 19 has no proof of it"
    }
  ]

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    {home, _key} = key!()
    %{conn: %{conn | host: "localhost"}, home: home}
  end

  defp ended!(open) do
    observe!([issue(1, body: @text, board_status: "In Progress")])

    run!(1, [mode: "steps", state: "waits", step: 20, left_open: open, message: "# Report"], [
      {19, "claude", "done", said("The server did not answer.")},
      {20, "program", "done", said("The report is ready.")}
    ])
  end

  defp tool(name, input) do
    tool = Enum.find(AshAi.exposed_tools(otp_app: :koba), &(&1.name == name))
    {:ok, arguments} = Koba.Api.ToolInput.check(tool, %{"input" => input}, %{})
    {:ok, %{data: data}, _} = AshAi.Tools.execute(tool, arguments, %{}, encode?: false)
    data
  end

  # The state of ticket 1 in each place.
  defp places(%{conn: conn, home: home}) do
    {:ok, page, _} = live(conn, "/tickets/example/repo/1")
    {:ok, tickets, _} = live(conn, "/tickets?cycle=all")
    {:ok, start, _} = live(conn, "/")
    {200, api} = ask(:get, "/api/tickets/example/repo/1")
    port = server!()
    {command, "", 0} = koba(home, port, ["show", "example/repo#1"])
    {_, _, wait} = koba(home, port, ["wait", "example/repo#1"])

    %{
      page: page,
      tickets: tickets,
      home: start,
      api: api,
      command: command,
      wait: wait,
      mcp: tool(:ticket, %{"repository" => "example/repo", "number" => "1"}),
      list: tool(:tickets, %{}).tickets
    }
  end

  test "K55-AC1 K55-AC2 each place shows the open end, its criteria, and no \"done\"", context do
    ended!(@open)
    places = places(context)

    assert has_element?(places.page, "[data-state-badge]", @words)
    assert has_element?(places.page, "#agent-state [data-phase=open]", @words)
    refute has_element?(places.page, "[data-state-badge]", ~r/^\s*done\s*$/)
    assert has_element?(places.tickets, "#ticket-example-repo-1 [data-state-badge]", @words)
    assert has_element?(places.home, "[data-state-badge]", @words)
    assert places.api["state"] == "run_ended_ticket_open"
    assert places.api["run"]["phase"] == "open"
    assert places.api["waiting_for"] == "person"
    assert places.command =~ ~r/^State: +run ended, ticket open, waits for the person$/m
    assert places.wait == 11
    assert places.mcp.state == :run_ended_ticket_open
    assert [%{state: :run_ended_ticket_open}] = places.list

    # What is open, with its reason.
    [%{"text" => text, "reason" => reason}] = @open
    assert has_element?(places.page, "#open-criteria [data-open-criterion=T2]", text)
    assert has_element?(places.page, "#open-criteria", reason)
    assert has_element?(places.page, "#last-look", "The server did not answer.")
    assert places.command =~ "Open: " <> text
    assert places.command =~ reason
    assert places.mcp.open_criteria == [%{id: "T2", text: text, reason: reason}]
    assert [%{"id" => "T2", "text" => ^text, "reason" => ^reason}] = places.api["open_criteria"]
  end

  test "K55-AC4 a proof for each criterion is \"done\" in each place", context do
    ended!([])
    places = places(context)
    assert has_element?(places.page, "[data-state-badge]", "Done")
    refute has_element?(places.page, "#open-criteria")
    assert has_element?(places.page, "#agent-state", "You can close the issue")
    assert has_element?(places.tickets, "#ticket-example-repo-1 [data-state-badge]", "Done")
    assert places.api["state"] == "done"
    assert places.wait == 6
    assert places.mcp.open_criteria == []
  end

  test "K55-AC5 the stored run of #58 ends with an open ticket, and then the issue closes", %{
    conn: conn
  } do
    {run, stored} = stored!("58")
    address = "/tickets/NakamaDevs/koba/58"
    {:ok, view, _} = live(conn, address)
    assert has_element?(view, "[data-state-badge]", @words)

    {:ok, ticket} = Koba.Board.ticket("NakamaDevs/koba", 58)
    assert [_, _ | _] = open = Scope.open(run, ticket)

    for criterion <- open do
      assert criterion["reason"] == "This run has no proof for each criterion"
      assert has_element?(view, "[data-open-criterion=#{criterion["id"]}]", criterion["reason"])
    end

    look = Enum.find(stored["steps"], &(&1["number"] == 19))["summary"]
    [first | _] = String.split(KobaWeb.Markdown.plain(look), ". ")
    assert has_element?(view, "#last-look", first)

    observe!("NakamaDevs/koba", [])
    close!("NakamaDevs/koba", 58)
    {:ok, view, _} = live(conn, address)
    assert has_element?(view, "[data-state-badge]", "Done")
    refute has_element?(view, "#open-criteria")
  end

  test "K55-AC6 the stored run of #38 failed, and its closed ticket shows only \"done\"", %{
    conn: conn
  } do
    {run, stored} = stored!("38")
    assert %{state: "failed", step: 11} = run
    observe!("NakamaDevs/koba", [])
    close!("NakamaDevs/koba", 38)
    {:ok, view, _} = live(conn, "/tickets/NakamaDevs/koba/38")

    document = view |> render() |> LazyHTML.from_fragment()
    assert document |> LazyHTML.query("[data-state-badge]") |> Enum.count() == 1
    assert has_element?(view, "[data-state-badge]", "Done")

    # No error, no "Send", no "Next", and no step of the old run.
    for selector <- [
          "#agent-state",
          "#agent [role=alert]",
          "#read-error",
          "#flash-error",
          "[phx-submit=work-say]",
          "textarea",
          "#go-on",
          "#current-step",
          "#later-steps"
        ],
        do: refute(has_element?(view, selector), selector)

    # The old error is in the history.
    [line | _] = String.split(stored["run"]["message"], "\n")
    text = line |> KobaWeb.Markdown.plain() |> String.slice(0, 60)

    assert has_element?(
             view,
             "#agent-history [data-run='#{run.id}'] [data-history-message]",
             text
           )
  end

  test "K55-AC16 the page of a ticket that closed after the last read reads it by itself", %{
    conn: conn
  } do
    observe!([issue(1), issue(2)])
    old = DateTime.add(DateTime.utc_now(), -20, :minute)
    Repo.update_all(Observer.Read, set: [read_at: old, started_at: old])
    test = self()
    closed_at = DateTime.add(old, 60)

    Application.put_env(:koba, :read_one, fn repository, number, _config ->
      send(test, {:read, repository, number})
      {:ok, %{issue: issue(1), tags: [], closed_at: closed_at}}
    end)

    on_exit(fn -> Application.delete_env(:koba, :read_one) end)
    start_supervised!({Task.Supervisor, name: Work.Programs})
    start_supervised!(Observer.One)

    {:ok, view, _} = live(conn, "/tickets/example/repo/1")
    render_async(view)
    assert_received {:read, "example/repo", "1"}
    assert has_element?(view, "[data-state-badge]", "Done")

    # A page that opens directly after it reads nothing.
    {:ok, view, _} = live(conn, "/tickets/example/repo/1")
    render_async(view)
    refute_received {:read, _, _}
    {:ok, tickets, _} = live(conn, "/tickets?cycle=all")
    refute has_element?(tickets, "#ticket-example-repo-1")
    assert has_element?(tickets, "#ticket-example-repo-2")
    refute has_element?(view, "#read-error")
  end
end
