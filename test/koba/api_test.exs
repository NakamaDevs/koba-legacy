defmodule Koba.ApiTest do
  @moduledoc "What the API gives. See `docs/specs/k29-use-koba-from-outside.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ApiFixture, except: [ask: 2]
  import Phoenix.LiveViewTest

  alias Koba.{Board, Observer, Repo, Work}
  alias Koba.Api.{State, Tools}

  @now ~U[2026-12-26 10:00:00Z]

  setup do
    start_supervised!(Koba.Jido)
    home!()
    :ok
  end

  # The answer as a program gets it.
  defp ask(action, arguments \\ %{}) do
    with {:ok, answer} <-
           State |> Ash.ActionInput.for_action(action, arguments) |> Ash.run_action(),
         do: answer |> Jason.encode!() |> Jason.decode!()
  end

  defp ticket(number, repository \\ "example/repo") do
    [owner, name] = String.split(repository, "/")
    ask(:ticket, %{owner: owner, name: name, number: to_string(number)})
  end

  defp step(answer, number), do: Enum.find(answer["run"]["steps"], &(&1["number"] == number))

  test "K29-AC1 the data comes from the present functions and tables" do
    observe!([issue(1), issue(2)])
    answer = ask(:status)
    assert [%{"name" => "example/repo", "open" => 2}] = answer["repositories"]

    assert answer["read_at"] ==
             DateTime.to_iso8601(Observer.report("example/repo").last_good_read)
  end

  test "K31-AC18 K33-AC2 the domain has the actions of the API and of the tools" do
    assert Application.get_env(:koba, :ash_domains) == [Koba.Api]
    assert Enum.sort(Ash.Domain.Info.resources(Koba.Api)) == [Koba.Api.Actions, State, Tools]

    names = fn resource -> Enum.sort(Enum.map(Ash.Resource.Info.actions(resource), & &1.name)) end

    assert names.(State) == [
             :answer,
             :page,
             :questions,
             :start,
             :status,
             :stop,
             :ticket,
             :tickets
           ]

    assert names.(Tools) == [:act, :page, :questions, :start, :status, :ticket, :tickets]

    for resource <- [State, Tools] do
      actions = Ash.Resource.Info.actions(resource)
      assert Enum.all?(actions, &(&1.type == :action and &1.returns == Ash.Type.Map))
      assert Ash.Resource.Info.fields(resource) == []
      assert Ash.Resource.Info.relationships(resource) == []
      assert Ash.DataLayer.data_layer(resource) == Ash.DataLayer.Simple
      assert Ash.Resource.Info.authorizers(resource) == []
    end

    # No tool uses an action of the API directly, so `stop` and `answer` are not tools.
    tools = for tool <- AshAi.Info.tools(Koba.Api), do: {tool.name, tool.resource, tool.action}
    assert Enum.sort(tools) == for(name <- names.(Tools), do: {name, Tools, name})
    assert Enum.sort(KobaWeb.Mcp.tools()) == names.(Tools)
    assert AshAi.Info.mcp_resources(Koba.Api) == []

    routes = AshJsonApi.Domain.Info.routes(Koba.Api)

    assert Enum.sort(Enum.map(routes, &{&1.method, &1.type, &1.route})) == [
             {:get, :route, "/questions"},
             {:get, :route, "/status"},
             {:get, :route, "/tickets"},
             {:get, :route, "/tickets/:owner/:name/:number"}
           ]

    assert AshJsonApi.Resource.Info.routes(State, Koba.Api) -- routes == []
  end

  test "K29-AC3 the status has the numbers of Home", %{conn: conn} do
    observe!([issue(1), issue(2, board_status: "Awaiting decision"), issue(3)])
    observe!("example/other", [issue(1), issue(4, board_status: "In review")])
    run = run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run)

    answer = ask(:status)
    assert answer["version"] == to_string(Application.spec(:koba, :vsn))
    assert {:ok, _, 0} = DateTime.from_iso8601(answer["read_at"])
    assert answer["questions"] == 1

    assert answer["repositories"] == [
             %{
               "name" => "example/other",
               "open" => 2,
               "started" => 1,
               "waiting" => 0,
               "in_work" => 0
             },
             %{
               "name" => "example/repo",
               "open" => 3,
               "started" => 1,
               "waiting" => 2,
               "in_work" => 0
             }
           ]

    {:ok, home, _} = live(conn, "/")
    assert has_element?(home, "#home-example-repo", "3 open tickets")
    assert has_element?(home, "#home-example-repo", "1 started")
    assert has_element?(home, "#home-example-repo", "2 for you")
    assert has_element?(home, "#home-example-other", "2 open tickets")
    refute has_element?(home, "#home-example-other", "for you")
  end

  test "K29-AC3 Koba without a read has no time" do
    assert %{"read_at" => nil, "repositories" => [], "questions" => 0} = ask(:status)
  end

  test "K29-AC4 all open tickets, or those of one repository" do
    observe!([issue(1), issue(2, board_status: "Awaiting decision")])
    observe!("example/linear", [issue("APP-7")])
    run!(1)

    tickets = ask(:tickets)["tickets"]

    assert Enum.map(tickets, &{&1["repository"], &1["number"]}) == [
             {"example/linear", "APP-7"},
             {"example/repo", 1},
             {"example/repo", 2}
           ]

    assert Enum.at(tickets, 1) == %{
             "repository" => "example/repo",
             "number" => 1,
             "title" => "Synthetic 1",
             "url" => "https://example.test/issues/1",
             "state" => "building",
             # The words that the pages show for this state (#75), and the pause of the ticket (#159).
             "text" => "Building",
             "pause" => nil,
             "waiting_for" => "agent",
             "step" => %{"number" => 7, "name" => "Tests and code"},
             "agent" => "working"
           }

    assert %{"waiting_for" => "person", "agent" => nil} = Enum.at(tickets, 2)

    assert [%{"number" => "APP-7"}] = ask(:tickets, %{repository: "example/linear"})["tickets"]
    assert ask(:tickets, %{repository: "example/none"})["tickets"] == []
  end

  test "K29-AC5 the page and the API give the same state and step", %{conn: conn} do
    observe!(for number <- 1..6, do: issue(number, board_status: "In Progress"))
    run!(2)
    asks = run!(3, state: "waits", mode: "steps", step: 4)
    {:ok, _} = Work.Attempts.start(asks, [], 4, "claude", state: "done")
    ask!(asks)
    run!(4, state: "failed", step: 9)
    run!(5, state: "waits", step: 20)
    run!(6, state: "waits", step: 11)
    observe!(for number <- 1..5, do: issue(number, board_status: "In Progress"))
    close!(6)

    list = ask(:tickets)["tickets"]

    states =
      for number <- 1..6 do
        {:ok, view, _} = live(conn, "/tickets/example/repo/#{number}")
        answer = ticket(number)
        # A ticket with the board status In Progress and no result has its own text on the page.
        text =
          if answer["state"] == "unknown",
            do: "Activity unknown",
            else: KobaWeb.CoreComponents.words(String.to_existing_atom(answer["state"]))

        assert has_element?(view, "[data-state-badge]", text)

        # A run with steps has them in its own list.
        steps = if number == 3, do: "#run-step-4", else: "#steps li[aria-current=step]"
        assert has_element?(view, steps, answer["step"]["name"])

        if number < 6 do
          entry = Enum.find(list, &(&1["number"] == number))
          for key <- ~w(state waiting_for), do: assert(entry[key] == answer[key])
          assert entry["step"]["number"] == answer["step"]["number"]
        end

        {answer["state"], answer["step"]["number"]}
      end

    assert states == [
             {"unknown", 6},
             {"building", 7},
             {"waiting_answer", 4},
             {"building", 9},
             {"run_ended_ticket_open", 20},
             {"done", 20}
           ]
  end

  test "K29-AC6 each step with its state, its decisions, and the sum of its tries" do
    observe!([issue(1)])

    run =
      run!(1, [mode: "steps", cost: 1.75, step: 7], [
        {1, "program", "done", said("The ticket has a text.") ++ [worked: 2]},
        {3, "claude", "failed", [worked: 300, cost: 0.5, old: true, payment: "API key"]},
        {3, "claude", "done",
         said("Two criteria.") ++ [worked: 400, cost: 0.75, payment: "API key"]},
        {7, "claude", "working", [worked: 60, cost: 0.5]}
      ])

    decide!(run, 3, "Use CSV", "The users have CSV files")
    answer = ticket(1)

    assert %{
             "state" => "working",
             "step" => 7,
             "started_at" => "2026-12-26T10:00:00Z",
             "finished_at" => nil,
             # Only the dollars that an API key pays. The try of step 7 has no record of its payment (#168).
             "cost" => 1.25
           } = answer["run"]

    assert Enum.map(answer["run"]["steps"], & &1["number"]) == Enum.to_list(1..20)

    assert step(answer, 3) == %{
             "number" => 3,
             "name" => "Requirements and spec",
             "state" => "done",
             "summary" => "Two criteria.",
             "tries" => 2,
             "decisions" => [%{"text" => "Use CSV", "reason" => "The users have CSV files"}],
             "seconds" => 700,
             "cost" => 1.25,
             "use" => "$1.25, an API key pays"
           }

    assert %{"state" => "not_needed", "tries" => 0, "seconds" => 0} = step(answer, 2)

    assert %{
             "state" => "working",
             "summary" => nil,
             "tries" => 1,
             "cost" => nil,
             "use" => "$0.50 at API prices, what pays: not known"
           } = step(answer, 7)

    assert %{"state" => "later", "cost" => nil} = step(answer, 8)
  end

  test "K29-AC7 no run, a run without separate steps, and two runs" do
    observe!([issue(1), issue(2), issue(3)])
    run!(2, cost: 0.25)

    run!(3,
      state: "stopped",
      cost: 2.0,
      started_at: ~U[2026-12-25 10:00:00Z],
      finished_at: ~U[2026-12-25 11:00:00Z]
    )

    run!(3, [mode: "steps"], [{1, "program", "done", []}])

    assert %{"run" => nil, "earlier_runs" => [], "questions" => []} = ticket(1)
    # A run without a record of its payment has no number of dollars, only the text (#168).
    assert %{"run" => %{"steps" => nil, "cost" => nil}, "earlier_runs" => []} = ticket(2)

    answer = ticket(3)
    assert length(answer["run"]["steps"]) == 20

    assert answer["earlier_runs"] == [
             %{
               "state" => "stopped",
               "started_at" => "2026-12-25T10:00:00Z",
               "finished_at" => "2026-12-25T11:00:00Z",
               "cost" => nil,
               # The text of the pages: money only with its payment (#168).
               "use" => "$2.00 at API prices, what pays: not known"
             }
           ]
  end

  test "K29-AC8 the questions of Home, and a question that is needed only later", %{conn: conn} do
    observe!([issue(1), issue(2), issue(3)])
    ask!(run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", []}]))
    run!(2, state: "asks", place: "rex", message: "Run this command?")
    later = run!(3, [mode: "steps", step: 6], [{3, "claude", "done", []}])
    ask!(later, %{"question" => "Which color does the page have?", "needed_step" => 12})

    assert [first, second] = Enum.sort_by(ask(:questions)["questions"], & &1["number"])

    assert %{
             "repository" => "example/repo",
             "number" => 1,
             "title" => "Synthetic 1",
             "question" => "Which format does the export use?",
             "needed_step" => 8,
             "waits" => "The code of the export.",
             "recommended" => %{"answer" => "CSV"},
             "answers" => [%{"name" => "JSON", "can_undo" => true}, %{"name" => "CSV"}],
             "on_page" => false
           } = first

    assert is_integer(first["id"])
    assert %{"id" => nil, "number" => 2, "question" => "Run this command?"} = second

    {:ok, home, _} = live(conn, "/")
    assert has_element?(home, "#agent-questions [data-question-of='1']", first["question"])
    assert has_element?(home, "#agent-questions [data-question-of='2']", second["question"])
    refute has_element?(home, "#agent-questions [data-question-of='3']")

    assert ticket(1)["questions"] == [first]
    assert ticket(2)["questions"] == [second]
    assert [%{"question" => "Which color" <> _, "needed_step" => 12}] = ticket(3)["questions"]
    assert ticket(3)["state"] == "building"
  end

  test "K31-AC8 K31-AC9 a question says if only the page can answer it" do
    observe!([issue(1), issue(2)])
    run = run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    Work.Questions.ask(run, hd(Work.Attempts.list(run)), questions(~w(product_choice koba:limit)))
    [first, second] = Work.Questions.open(run)
    run!(2, state: "asks", place: "rex", message: "Run this command?")

    assert [%{"only_page" => false}, %{"only_page" => false}] = ticket(1)["questions"]
    assert [%{"only_page" => true, "id" => nil}] = ticket(2)["questions"]
    assert ticket(1)["closed_questions"] == []

    Work.Questions.answered([{first, "CSV"}], "api")
    Work.Questions.close([second], "stop", nil)
    assert ticket(1)["closed_questions"] == [first.id, second.id]
    assert ticket(1)["questions"] == []

    Work.Questions.ask(run, List.last(more!(run)), questions(~w(koba:evidence destroys_data)))
    assert [%{"only_page" => true}, %{"only_page" => true}] = ticket(1)["questions"]
  end

  defp questions(kinds),
    do: for(kind <- kinds, do: Map.put(Koba.AgentFixture.question(), "reason", kind))

  defp more!(run) do
    {:ok, _} = Work.Attempts.start(run, Work.Attempts.list(run), 12, "program", state: "returned")
    Work.Attempts.list(run)
  end

  test "K31-AC11 the run has its ID and the phase of the page" do
    observe!(for number <- 1..10, do: issue(number))
    ended = [finished_at: @now]

    for {{fields, phase}, number} <-
          Enum.with_index(
            [
              {[state: "working"], "works"},
              {[state: "starting"], "works"},
              {[state: "asks", place: "rex"], "decision"},
              {[state: "waits", step: 15], "test"},
              {[state: "waits", step: 20, left_open: []], "done"},
              {[state: "waits", step: 20], "open"},
              {[state: "waits"], "message"},
              {[state: "failed"] ++ ended, "failed"},
              {[state: "stopped"] ++ ended, "stopped"},
              {[state: "interrupted"] ++ ended, "interrupted"}
            ],
            1
          ) do
      run = run!(number, fields)
      assert %{"id" => id, "phase" => ^phase} = ticket(number)["run"]
      assert id == run.id
    end

    # An open question that a later step needs does not stop the run, and one of an earlier run does
    # not count.
    run =
      run!(1, [mode: "steps", state: "stopped", number: "11"] ++ ended, [
        {3, "claude", "done", []}
      ])

    ask!(run)
    observe!([issue(11)])
    assert ticket(11)["run"]["phase"] == "decision"
    run = run!(11, [mode: "steps", state: "waits", step: 11], [{3, "claude", "done", []}])
    assert %{"id" => id, "phase" => "message"} = ticket(11)["run"]
    assert id == run.id
    ask!(run)
    assert ticket(11)["run"]["phase"] == "decision"
    Work.update(run, state: "working")
    assert ticket(11)["run"]["phase"] == "works"
  end

  test "K29-AC9 messages, events, folders, and differences stay in Koba" do
    observe!([issue(1)])
    home = Work.home()

    run =
      run!(
        1,
        [
          mode: "steps",
          state: "waits",
          message: "SECRET-MESSAGE",
          prompt: "SECRET-PROMPT",
          folder: "/Users/somebody/SECRET-FOLDER",
          events: [%{"event" => "say", "text" => "SECRET-EVENT"}]
        ],
        [
          {3, "claude", "failed",
           [message: "SECRET-TEXT", events: [%{"text" => "SECRET-EVENT"}]]},
          {7, "claude", "done",
           said("I wrote /Users/somebody/SECRET-FILE.ex, and /api/status works.") ++
             [prompt: "SECRET-PROMPT", message: "SECRET-TEXT", proof: %{"a" => "SECRET-PROOF"}]}
        ]
      )

    decide!(run, 7, "The file is ~/SECRET-PATH/a.txt.", "`#{home}/SECRET-HOME` is private")

    ask!(run, %{
      "why_now" => "The change is in file:///tmp/SECRET-TMP/x.",
      "control" => %{"files" => ["mise.toml"], "diff" => "SECRET-DIFF", "reasons" => []}
    })

    answers = [ask(:status), ask(:tickets), ticket(1), ask(:questions)]
    for answer <- answers, do: refute(Jason.encode!(answer) =~ "SECRET")

    answer = ticket(1)
    assert step(answer, 7)["summary"] == "I wrote [path], and /api/status works."

    assert step(answer, 7)["decisions"] == [
             %{"text" => "The file is [path].", "reason" => "`[path]` is private"}
           ]

    assert [%{"on_page" => true, "why_now" => "The change is in [path]."}] = answer["questions"]
  end

  test "K29-AC9 only a path of this computer goes away" do
    for {text, clean} <- [
          {"Read /Users/a/b.ex:12 now", "Read [path] now"},
          {"HOME=/home/a, and (/private/tmp/x)", "HOME=[path], and ([path])"},
          {"/Users/a/My\\ Folder/x and '/opt/homebrew/bin'", "[path] and '[path]'"},
          {"https://example.test/Users/a and lib/tmp/x", :same},
          {"GET /api/tickets/OWNER/NAME/7 or /home", :same},
          {"~ 5 minutes, and 3/4", :same}
        ] do
      assert Koba.Api.Answer.clean(text) == if(clean == :same, do: text, else: clean)
    end
  end

  test "K29-AC15 an unknown ticket is not an error of the store" do
    observe!([issue(1)])
    assert {:error, error} = ticket(99)
    assert [%Ash.Error.Query.NotFound{}] = error.errors
    assert {:error, _} = ticket("APP-1")
    assert {:error, _} = ticket(1, "example/none")
    assert ticket(1)["number"] == 1
  end

  test "K29-AC6 the ticket has its rule, its evidence, and its pull requests" do
    observe!([issue(1, board_status: "Awaiting decision")])

    Repo.insert!(%Koba.Pulls.Read{
      repository: "example/repo",
      read_at: @now,
      pulls: [
        %{
          "number" => 5,
          "title" => "Add it (#1)",
          "url" => "https://github.com/example/repo/pull/5",
          "branch" => "feat/GH-1-synthetic",
          "base" => "main",
          "head" => "abc",
          "merge_commit" => "def",
          "merged_at" => "2026-12-25T10:00:00Z",
          "updated_at" => "2026-12-25T10:00:00Z",
          "closes" => []
        }
      ]
    })

    answer = ticket(1)
    {:ok, shown} = Board.ticket("example/repo", 1)
    assert answer["rule"] == shown.finding.rule
    assert answer["quote"] == shown.finding.quote
    assert answer["step"]["reason"] == shown.step.reason
    assert {:ok, _, 0} = DateTime.from_iso8601(answer["read_at"])

    assert [%{"number" => 5, "state" => "merged", "base" => "main", "place" => "on main"}] =
             answer["pulls"]
  end
end
