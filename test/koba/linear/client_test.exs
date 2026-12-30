defmodule Koba.Linear.ClientTest do
  use ExUnit.Case, async: true

  alias Koba.Linear.Client

  @options [key: "synthetic", plug: {Req.Test, __MODULE__}]

  defp issue_node(number, more \\ %{}) do
    Map.merge(
      %{
        identifier: "APP-#{number}",
        previousIdentifiers: [],
        title: "Synthetic #{number}",
        url: "https://example.test/APP-#{number}",
        createdAt: "2026-12-14T08:00:00.123Z",
        startedAt: nil,
        completedAt: nil,
        canceledAt: nil,
        description: nil,
        state: %{name: "Backlog", type: "backlog"},
        project: %{id: "p1"},
        labels: %{nodes: [%{name: "bug"}]},
        attachments: %{nodes: []},
        comments: %{nodes: []}
      },
      more
    )
  end

  defp stub(parent \\ self(), fun) do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(body)
      send(parent, {:request, body, conn})
      Req.Test.json(conn, fun.(body["variables"]))
    end)
  end

  defp page(nodes, next \\ nil),
    do: %{
      data: %{issues: %{nodes: nodes, pageInfo: %{hasNextPage: next != nil, endCursor: next}}}
    }

  test "K7-AC1 reads every page of the open issues of the projects" do
    review =
      issue_node(2, %{
        previousIdentifiers: ["OLD-9"],
        startedAt: "2026-12-16T08:00:00.000Z",
        state: %{name: "In Review", type: "started"},
        project: %{id: "p1", name: "Server"},
        labels: %{
          nodes: [%{name: "bug", parent: nil}, %{name: "Mobile", parent: %{name: "Component"}}]
        },
        attachments: %{
          nodes: [%{url: "https://github.com/Example/App/pull/4"}, %{url: "https://example.test"}]
        },
        comments: %{
          nodes: [
            %{body: "Note", url: "https://example.test/c", createdAt: "2026-12-15T08:00:00Z"}
          ]
        }
      })

    stub(fn
      %{"after" => nil} -> page([issue_node(1)], "next")
      %{"after" => "next"} -> page([review])
    end)

    assert {:ok, [one, two]} = Client.open(["p1", "p2"], %{}, @options)

    assert_received {:request,
                     %{
                       "query" => query,
                       "variables" => %{"filter" => %{"project" => project} = filter}
                     }, conn}

    assert query =~ ~r/\A\s*query/
    refute query =~ "mutation"
    assert project == %{"id" => %{"in" => ["p1", "p2"]}}
    refute Map.has_key?(filter, "or")
    assert Plug.Conn.get_req_header(conn, "authorization") == ["synthetic"]

    assert %{project: "p1", pulls: [], issue: %{number: "APP-1", board_status: "Todo", body: ""}} =
             one

    assert two.pulls == ["example/app"]
    assert [<<"https://github.com/", _::binary>>] = two.issue.links
    assert %{board_status: "In review", aliases: ["OLD-9"]} = two.issue

    # A label in a group has the name of its group, and the issue has the name of its project (#151).
    assert %{labels: ["bug", "Component:Mobile"], project: "Server"} = two.issue
    assert %{labels: ["bug"], project: nil} = one.issue
    assert two.issue.board_status_at == ~U[2026-12-16 08:00:00Z]
    assert [%{body: "Note", created_at: ~U[2026-12-15 08:00:00Z]}] = two.issue.comments
  end

  test "K39-AC8 says whose ticket it is, and its priority" do
    nodes = [
      issue_node(1, %{assignee: %{isMe: true}, priority: 1}),
      issue_node(2, %{assignee: %{isMe: false}, priority: 4.0}),
      issue_node(3, %{assignee: nil, priority: 0})
    ]

    stub(fn _ -> page(nodes) end)
    {:ok, found} = Client.open(["p1"], %{}, @options)

    assert Enum.map(found, &{&1.issue.assigned, &1.issue.priority}) ==
             [{:me, 1}, {:other, 4}, {:nobody, nil}]

    assert_received {:request, %{"query" => query}, _}
    # The page People needs the name of the person (#48).
    assert query =~ "assignee { isMe name displayName }"
  end

  test "K47-AC1 says which cycle is the current one, and if the ticket is in it" do
    cycle = %{
      number: 12,
      name: nil,
      startsAt: "2026-12-22T08:00:00.000Z",
      endsAt: "2027-01-05T08:00:00.000Z",
      isActive: true
    }

    next = %{cycle | number: 13, name: "Next one", isActive: false}
    team = %{cyclesEnabled: true, activeCycle: cycle}

    nodes = [
      issue_node(1, %{
        team: team,
        cycle: cycle,
        dueDate: "2026-12-30",
        updatedAt: "2026-12-28T08:00:00.000Z"
      }),
      issue_node(2, %{team: team, cycle: next}),
      issue_node(3, %{team: team, cycle: nil}),
      issue_node(4, %{team: %{cyclesEnabled: true, activeCycle: nil}, cycle: nil}),
      issue_node(5, %{team: %{cyclesEnabled: false, activeCycle: nil}, cycle: nil})
    ]

    stub(fn _ -> page(nodes) end)
    {:ok, found} = Client.open(["p1"], %{}, @options)
    [one, two, three, four, five] = Enum.map(found, & &1.issue)

    assert one.cycle == %{
             "source" => "cycle",
             "name" => "Cycle 12",
             "start" => "2026-12-22",
             "end" => "2027-01-05",
             "current" => true,
             "own" => "Cycle 12"
           }

    assert {one.due, one.updated_at} == {"2026-12-30", ~U[2026-12-28 08:00:00Z]}
    assert %{"name" => "Cycle 12", "current" => false, "own" => "Next one"} = two.cycle
    assert %{"current" => false, "own" => nil} = three.cycle
    assert four.cycle == %{"source" => nil, "why" => "no_current_cycle"}
    assert five.cycle == %{"source" => nil, "why" => "no_cycles"}
  end

  test "a status gets its meaning from the file, a known name, or its type" do
    states = [
      {"Ready for QA", "started"},
      {"in qa", "started"},
      {"Cooking", "started"},
      {"Icebox", "backlog"},
      {"Inbox", "triage"},
      {"Next", "unstarted"}
    ]

    nodes =
      for {{name, type}, n} <- Enum.with_index(states),
          do: issue_node(n, %{state: %{name: name, type: type}})

    stub(fn _ -> page(nodes) end)

    {:ok, found} =
      Client.open(["p1"], %{"statuses" => %{"Ready for QA" => "Manual testing"}}, @options)

    assert Enum.map(found, & &1.issue.board_status) ==
             ["Manual testing", "In QA", "In Progress", "Todo", "Todo", "Todo"]
  end

  test "K8-AC1 reads only the active tickets when the file says so" do
    stub(fn _ -> page([]) end)
    assert {:ok, []} = Client.open(["p1"], %{"tickets" => "active"}, @options)
    assert_received {:request, %{"variables" => %{"filter" => %{"or" => [cycle, state]}}}, _}
    assert cycle == %{"cycle" => %{"isActive" => %{"eq" => true}}}
    assert state == %{"state" => %{"type" => %{"eq" => "started"}}}
  end

  test "K39-AC5 reads the open issues that have no project of the file" do
    node = fn number, project ->
      number |> issue_node() |> Map.put(:project, project)
    end

    stub(fn
      %{"after" => nil} ->
        page([node.(1, nil)], "next")

      %{"after" => "next"} ->
        page([Map.put(node.(2, %{id: "p9", name: "Shop"}), :cycle, %{isActive: true})])
    end)

    assert Client.elsewhere(["p1"], %{}, @options) ==
             {:ok,
              [
                %{
                  "number" => "APP-1",
                  "aliases" => [],
                  "title" => "Synthetic 1",
                  "url" => "https://example.test/APP-1",
                  "project" => nil,
                  "in_cycle" => false
                },
                %{
                  "number" => "APP-2",
                  "aliases" => [],
                  "title" => "Synthetic 2",
                  "url" => "https://example.test/APP-2",
                  "project" => %{"id" => "p9", "name" => "Shop"},
                  "in_cycle" => true
                }
              ]}

    assert_received {:request, %{"query" => query, "variables" => %{"filter" => filter}}, _}
    refute query =~ "mutation"
    assert filter["state"] == %{"type" => %{"nin" => ~w(completed canceled duplicate)}}

    other = %{
      "or" => [%{"project" => %{"null" => true}}, %{"project" => %{"id" => %{"nin" => ["p1"]}}}]
    }

    assert filter["and"] == [other]
  end

  test "K39-AC5 reads only the active ones when the file says so" do
    stub(fn _ -> page([]) end)
    assert {:ok, []} = Client.elsewhere([], %{"tickets" => "active"}, @options)
    assert_received {:request, %{"variables" => %{"filter" => %{"and" => [_, active]}}}, _}
    assert %{"or" => [%{"cycle" => _}, %{"state" => _}]} = active
  end

  test "K8-AC2 reads issues by number, a hundred at a time" do
    stub(fn %{"filter" => %{"number" => %{"in" => [first | _]}}} ->
      page([issue_node(first, %{project: nil})])
    end)

    numbers = for n <- 1..150, do: "APP-#{n}"
    assert {:ok, [one, two]} = Client.numbered(numbers, %{}, @options)
    assert {one.issue.number, one.project, two.issue.number} == {"APP-1", nil, "APP-101"}
    assert Client.numbered([], %{}, @options) == {:ok, []}
  end

  test "K9-AC2 keeps a completed project only when it has open issues" do
    project = fn id, type, issues ->
      %{id: id, name: id, description: "", status: %{type: type}, issues: %{nodes: issues}}
    end

    projects = [
      project.("started", "started", []),
      project.("left", "completed", [%{id: "issue"}]),
      project.("done", "completed", [])
    ]

    Req.Test.stub(__MODULE__, fn conn ->
      Req.Test.json(conn, %{
        data: %{
          organization: %{urlKey: "example"},
          teams: %{nodes: [%{key: "APP"}]},
          projects: %{pageInfo: %{hasNextPage: false, endCursor: nil}, nodes: projects}
        }
      })
    end)

    assert {:ok, %{workspace: "example", teams: ["APP"], projects: found}} =
             Client.workspace(@options)

    assert Enum.map(found, & &1["id"]) == ["started", "left"]
  end

  test "K22-AC1 reads the open states of the teams of the projects" do
    stub(fn %{"id" => id} ->
      states = [%{name: "Ready", type: "unstarted"}, %{name: id, type: "started"}]
      states = [%{name: "Done", type: "completed"} | states]
      %{data: %{project: %{teams: %{nodes: [%{states: %{nodes: states}}]}}}}
    end)

    assert {:ok, states} = Client.states(["p1", "p2"], @options)
    assert Enum.map(states, & &1["name"]) == ["Ready", "p1", "p2"]
    assert Client.meaning(hd(states), %{}) == "Todo"
    assert Client.meaning(hd(states), %{"Ready" => "In QA"}) == "In QA"
  end

  test "no project needs no request" do
    assert Client.open([], %{}, @options) == {:ok, []}
  end

  test "K7-AC6 a missing key and an error have a name" do
    assert Client.open(["p1"], %{}, Keyword.put(@options, :key, nil)) == {:error, :no_linear_key}
    stub(fn _ -> %{errors: [%{message: "Bad"}]} end)
    assert Client.open(["p1"], %{}, @options) == {:error, {:graphql, ["Bad"]}}
  end

  test "gives the closed issues of the numbers, also after a move to another team" do
    closed = %{state: %{name: "Done", type: "completed"}, completedAt: "2026-12-20T08:00:00.000Z"}
    moved = issue_node(30, closed)

    stub(fn
      %{"team" => "APP", "numbers" => [1, 2]} -> page([issue_node(1, closed), issue_node(2)])
      %{"team" => "OLD"} -> page([])
      %{"id" => "OLD-9"} -> %{data: %{issue: moved}}
      %{"id" => "OLD-8"} -> %{errors: [%{message: "Entity not found: Issue"}], data: nil}
    end)

    assert {:ok, found} = Client.closed(["APP-1", "APP-2", "OLD-8", "OLD-9"], @options)

    assert Enum.map(found, &{&1["number"], &1["title"], &1["closed_at"]}) == [
             {"APP-1", "Synthetic 1", "2026-12-20T08:00:00.000Z"},
             {"OLD-9", "Synthetic 30", "2026-12-20T08:00:00.000Z"}
           ]
  end

  test "K12 reads the projects and the activity, with queries only" do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"query" => query, "variables" => variables} = Jason.decode!(body)
      refute query =~ "mutation"
      field = if query =~ "projects(", do: :projects, else: :issues
      if field == :issues, do: assert(%{"filter" => %{"or" => [_, _]}} = variables)

      Req.Test.json(conn, %{
        data: %{field => %{nodes: [%{id: "one"}], pageInfo: %{hasNextPage: false}}}
      })
    end)

    assert {:ok, [%{"id" => "one"}]} = Client.projects(@options)
    assert {:ok, [%{"id" => "one"}]} = Client.activity(~U[2026-12-25 09:00:00Z], @options)
  end

  test "K55-AC11 one issue in any state, with one request" do
    stub(fn %{"id" => "APP-7"} -> %{data: %{issue: issue_node(7)}} end)

    assert {:ok, %{issue: %{number: "APP-7"}, closed_at: nil}} =
             Client.one("APP-7", %{}, @options)

    assert_received {:request, %{"query" => query}, _}
    refute query =~ "mutation"
    refute_received {:request, _, _}

    for {type, field} <- [{"completed", :completedAt}, {"canceled", :canceledAt}] do
      node =
        issue_node(7, %{
          :state => %{name: "Ended", type: type},
          field => "2026-12-28T09:00:00.123Z"
        })

      stub(fn _ -> %{data: %{issue: node}} end)
      assert {:ok, %{closed_at: closed_at}} = Client.one("APP-7", %{}, @options)
      assert DateTime.truncate(closed_at, :second) == ~U[2026-12-28 09:00:00Z]
    end
  end

  test "K55-AC13 an issue that Linear does not have" do
    stub(fn _ -> %{data: nil, errors: [%{message: "Entity not found: Issue"}]} end)
    assert Client.one("APP-99", %{}, @options) == {:error, :not_found}
  end
end
