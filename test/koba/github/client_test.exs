defmodule Koba.GitHub.ClientTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Koba.GitHub.Client

  defp respond(conn, issues, page) do
    Req.Test.json(conn, %{
      data: %{
        repository: %{
          refs: %{nodes: [%{name: "server-v0.16.1"}]},
          issues: %{pageInfo: page, nodes: issues}
        }
      }
    })
  end

  defp issue_node(number) do
    %{
      number: number,
      title: "Synthetic #{number}",
      url: "https://example.test/issues/#{number}",
      createdAt: "2026-12-14T08:00:00Z",
      body: "Body",
      issueType: %{name: "Bug"},
      labels: %{nodes: [%{name: "component:server"}]},
      projectItems: %{
        nodes: [%{fieldValueByName: %{name: "In Progress", updatedAt: "2026-12-16T08:00:00Z"}}]
      },
      comments: %{
        nodes: [%{body: "Note", url: "https://example.test/c", createdAt: "2026-12-15T08:00:00Z"}]
      }
    }
  end

  test "reads the text of one issue" do
    Req.Test.stub(__MODULE__, fn conn ->
      comment = %{body: "Yes", author: %{login: "person"}}
      issue = %{title: "A", url: "https://x.test", body: "Text", comments: %{nodes: [comment]}}
      Req.Test.json(conn, %{data: %{repository: %{issue: issue}}})
    end)

    options = [token: "synthetic", plug: {Req.Test, __MODULE__}]
    assert {:ok, issue} = Client.issue("example/repo", 7, options)
    assert %{title: "A", body: "Text", comments: [%{author: "person", body: "Yes"}]} = issue

    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{data: %{repository: %{issue: nil}}}))
    assert Client.issue("example/repo", 8, options) == {:error, :not_found}
  end

  test "reads every page and normalizes the issues" do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      case Jason.decode!(body)["variables"]["after"] do
        nil -> respond(conn, [issue_node(1)], %{hasNextPage: true, endCursor: "next"})
        "next" -> respond(conn, [issue_node(2)], %{hasNextPage: false, endCursor: nil})
      end
    end)

    assert {:ok, %{issues: [first, second], tags: ["server-v0.16.1"]}} =
             Client.read("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})

    assert first.number == 1
    assert first.board_status == "In Progress"
    assert first.board_status_at == ~U[2026-12-16 08:00:00Z]
    assert first.type == "Bug"
    assert first.labels == ["component:server"]
    assert [%{body: "Note", created_at: ~U[2026-12-15 08:00:00Z]}] = first.comments
    assert second.number == 2
  end

  test "K39-AC8 says whose ticket it is, and its priority" do
    node = fn number, viewers, priority ->
      board = %{
        fieldValueByName: %{name: "In Progress", updatedAt: "2026-12-16T08:00:00Z"},
        priority: priority && %{name: priority}
      }

      number
      |> issue_node()
      |> Map.merge(%{
        assignees: %{nodes: Enum.map(viewers, &%{isViewer: &1})},
        projectItems: %{nodes: [board]}
      })
    end

    nodes = [
      node.(1, [false, true], "Urgent"),
      node.(2, [false], "p1"),
      node.(3, [], "Medium"),
      node.(4, [], "P3"),
      node.(5, [], "Someday"),
      node.(6, [], nil),
      Map.put(node.(7, [], nil), :projectItems, %{nodes: []})
    ]

    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:query, Jason.decode!(body)["query"]})
      respond(conn, nodes, %{hasNextPage: false, endCursor: nil})
    end)

    {:ok, %{issues: issues}} =
      Client.read("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})

    assert Enum.map(issues, &{&1.assigned, &1.priority}) == [
             {:me, 1},
             {:other, 2},
             {:nobody, 3},
             {:nobody, 4},
             {:nobody, nil},
             {:nobody, nil},
             {:nobody, nil}
           ]

    assert_received {:query, query}
    # The page People needs the name of the account (#48).
    assert query =~ ~r/assignees\(first: \d+\) \{ nodes \{ isViewer login \} \}/
  end

  describe "K47-AC2" do
    defp board_node(number, status, more) do
      item = %{
        fieldValueByName: status && %{name: status, updatedAt: "2026-12-16T08:00:00Z"},
        fieldValues: %{nodes: [%{} | more[:values] || []]},
        project: %{
          status: %{options: Enum.map(~w(Icebox Todo Backlog) ++ ["In review"], &%{name: &1})},
          fields: %{
            nodes: [
              %{}
              | if(more[:iterations],
                  do: [%{configuration: %{iterations: more[:iterations]}}],
                  else: []
                )
            ]
          }
        }
      }

      number
      |> issue_node()
      |> Map.merge(%{projectItems: %{nodes: [item]}, milestone: more[:milestone]})
    end

    defp cycles(nodes) do
      Req.Test.stub(__MODULE__, &respond(&1, nodes, %{hasNextPage: false, endCursor: nil}))
      options = [token: "synthetic", plug: {Req.Test, __MODULE__}]
      {:ok, %{issues: issues}} = Client.read("example/repo", options)
      issues
    end

    test "an iteration for today is the cycle" do
      today = NaiveDateTime.local_now() |> NaiveDateTime.to_date()
      now = %{title: "Sprint 3", startDate: Date.add(today, -7), duration: 8}
      next = %{title: "Sprint 4", startDate: Date.add(today, 1), duration: 8}
      board = &board_node(&1, "Todo", iterations: [now, next], values: &2)
      [one, two, three] = cycles([board.(1, [now]), board.(2, [next]), board.(3, [])])

      assert one.cycle == %{
               "source" => "iteration",
               "name" => "Sprint 3",
               "start" => Date.to_iso8601(Date.add(today, -7)),
               "end" => Date.to_iso8601(today),
               "current" => true,
               "own" => "Sprint 3"
             }

      assert %{"name" => "Sprint 3", "current" => false, "own" => "Sprint 4"} = two.cycle
      assert %{"current" => false, "own" => nil} = three.cycle

      [gap] = cycles([board_node(1, "Todo", iterations: [next])])
      assert gap.cycle == %{"source" => "status", "current" => true, "why" => "iteration_gap"}
    end

    test "without one, the column Status decides" do
      statuses = ["Icebox", "Todo", "Backlog", "In review", "Needs spec", "Done", nil]

      issues =
        cycles(for {status, n} <- Enum.with_index(statuses, 1), do: board_node(n, status, []))

      assert Enum.map(issues, & &1.cycle["source"]) |> Enum.uniq() == ["status"]

      assert Enum.map(issues, & &1.cycle["current"]) == [
               false,
               true,
               false,
               true,
               false,
               false,
               false
             ]

      [none] = cycles([Map.put(issue_node(1), :projectItems, %{nodes: []})])
      assert none.cycle == %{"source" => nil, "why" => "no_board"}
      [hidden] = cycles([Map.delete(issue_node(1), :projectItems)])
      assert hidden.cycle == %{"source" => nil, "why" => "no_access"}
    end

    test "the date is from the board, and then from the milestone" do
      date = &%{date: &2, field: %{name: &1}}
      milestone = %{dueOn: "2027-02-01T00:00:00Z"}
      dates = [date.("Start Date", "2026-12-01"), date.("Target Date", "2026-12-31")]

      [one, two, three] =
        cycles([
          board_node(1, "Todo", values: dates, milestone: milestone),
          board_node(2, "Todo", milestone: milestone),
          board_node(3, "Todo", [])
        ])

      assert {one.due, two.due, three.due} == {"2026-12-31", "2027-02-01", nil}
    end
  end

  test "K1-AC3 sends only the read query" do
    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:request, conn.method, conn.request_path, Jason.decode!(body)["query"]})
      respond(conn, [], %{hasNextPage: false, endCursor: nil})
    end)

    assert {:ok, _} =
             Client.read("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})

    assert_received {:request, "POST", "/graphql", "query" <> _ = query}
    refute query =~ "mutation"
    refute_received {:request, _, _, _}
  end

  test "K1-AC3 the client has no function that writes" do
    assert Client.__info__(:functions) == [
             closed: 1,
             closed: 2,
             issue: 2,
             issue: 3,
             labels: 2,
             labels: 3,
             one: 2,
             one: 3,
             pulls: 2,
             pulls: 3,
             read: 1,
             read: 2,
             releases: 1,
             releases: 2,
             repositories: 1,
             repositories: 2,
             statuses: 1,
             statuses: 2
           ]
  end

  test "K22-AC1 reads the names of the statuses of the boards" do
    stub_board = fn conn ->
      Req.Test.json(conn, %{
        data: %{
          repository: %{
            projectsV2: %{
              nodes: [
                %{field: %{options: [%{name: "Todo"}, %{name: "Ready"}]}},
                %{field: %{options: [%{name: "Ready"}]}},
                %{field: nil},
                nil
              ]
            }
          }
        }
      })
    end

    assert Client.statuses("example/app", token: "synthetic", plug: stub_board) ==
             {:ok, ["Todo", "Ready"]}
  end

  test "an HTTP error and a GraphQL error are errors" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 502, "bad gateway"))
    options = [token: "synthetic", plug: {Req.Test, __MODULE__}, retry: false]
    assert {:error, {:http, 502}} = Client.read("example/repo", options)

    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{errors: [%{message: "limit"}]}))
    assert {:error, {:graphql, ["limit"]}} = Client.read("example/repo", options)
  end

  test "K9-AC1 reads the tickets when the token has no access to project boards" do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      if Jason.decode!(body)["query"] =~ "projectItems" do
        message = "The 'name' field requires one of the following scopes: ['read:project']"
        Req.Test.json(conn, %{errors: [%{message: message}]})
      else
        node = Map.delete(issue_node(1), :projectItems)
        respond(conn, [node], %{hasNextPage: false, endCursor: nil})
      end
    end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, %{issues: [issue], tags: ["server-v0.16.1"]}} =
                 Client.read("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})

        assert {issue.number, issue.board_status} == {1, nil}
      end)

    assert log =~ "read:project"
  end

  test "K3-AC3 reads the counts of the repositories of an owner, on every page" do
    parent = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"query" => query, "variables" => variables} = Jason.decode!(body)
      send(parent, {:query, query})

      node = %{
        nameWithOwner: "Example/#{variables["after"] || "first"}",
        url: "https://example.test",
        isArchived: false,
        isPrivate: false,
        pushedAt: "2026-12-21T10:00:00Z",
        issues: %{totalCount: 32},
        pullRequests: %{totalCount: 5},
        defaultBranchRef:
          if(variables["after"], do: nil, else: %{target: %{history: %{totalCount: 7}}})
      }

      page = %{hasNextPage: variables["after"] == nil, endCursor: "second"}

      Req.Test.json(conn, %{
        data: %{repositoryOwner: %{repositories: %{pageInfo: page, nodes: [node]}}}
      })
    end)

    assert {:ok, [first, second]} =
             Client.repositories("Example", token: "synthetic", plug: {Req.Test, __MODULE__})

    assert %{"repository" => "Example/first", "issues" => 32, "pulls" => 5, "commits" => 7} =
             first

    # K49-AC11: Koba sends the text of a public repository only.
    assert first["private"] == false

    # An empty repository has no default branch.
    assert %{"repository" => "Example/second", "commits" => 0} = second
    assert_received {:query, "query" <> _ = query}
    refute query =~ "mutation"
  end

  test "K10 reads the open pull requests, and the merged ones until the last read" do
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"query" => query, "variables" => variables} = Jason.decode!(body)
      refute query =~ "mutation"

      node = fn number, updated, changes ->
        Map.merge(
          %{
            number: number,
            title: "Synthetic",
            url: "https://example.test/pull/#{number}",
            isDraft: false,
            headRefName: "fix/app-7",
            baseRefName: "main",
            updatedAt: updated,
            mergedAt: updated,
            headRefOid: "abc",
            isCrossRepository: false,
            mergeCommit: %{oid: "def"},
            closingIssuesReferences: %{
              nodes: [%{number: 7, repository: %{nameWithOwner: "example/repo"}}]
            }
          },
          changes
        )
      end

      open = %{
        mergedAt: nil,
        assignees: %{nodes: [%{login: "example"}]},
        mergeCommit: nil,
        mergeable: "CONFLICTING",
        reviewDecision: "CHANGES_REQUESTED",
        commits: %{nodes: [%{commit: %{statusCheckRollup: %{state: "FAILURE"}}}]}
      }

      nodes =
        case variables["states"] do
          ["OPEN"] ->
            [node.(1, "2026-01-01T08:00:00Z", open)]

          ["MERGED"] ->
            [node.(2, "2026-12-20T08:00:00Z", %{}), node.(3, "2026-12-01T08:00:00Z", %{})]
        end

      page = %{hasNextPage: variables["states"] == ["MERGED"], endCursor: "next"}

      Req.Test.json(conn, %{data: %{repository: %{pullRequests: %{pageInfo: page, nodes: nodes}}}})
    end)

    options = [token: "synthetic", plug: {Req.Test, __MODULE__}]
    assert {:ok, [open, merged]} = Client.pulls("example/repo", ~U[2026-12-10 08:00:00Z], options)

    assert %{"number" => 1, "conflict" => true, "checks" => "FAILURE", "merged_at" => nil} = open
    assert open["assignee"] == "example"
    assert %{"review" => "CHANGES_REQUESTED", "closes" => ["example/repo#7"]} = open
    assert %{"number" => 2, "conflict" => false, "checks" => nil} = merged
    assert %{"head" => "abc", "merge_commit" => "def", "fork" => false} = merged
    assert open["merge_commit"] == nil
  end

  describe "#107 GitHub refuses a field of the pull requests" do
    defp refused(errors) do
      node = fn number, rollup ->
        %{
          number: number,
          title: "Synthetic #{number}",
          url: "https://example.test/pull/#{number}",
          isDraft: false,
          headRefName: "fix/GH-7",
          baseRefName: "main",
          updatedAt: "2026-12-20T08:00:00Z",
          mergedAt: nil,
          reviewDecision: "APPROVED",
          closingIssuesReferences: %{nodes: []},
          commits: %{nodes: [%{commit: %{statusCheckRollup: rollup}}]}
        }
      end

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        open? = Jason.decode!(body)["variables"]["states"] == ["OPEN"]

        nodes =
          if open?, do: [node.(1, nil), node.(2, %{state: "SUCCESS"}), node.(3, nil)], else: []

        page = %{pageInfo: %{hasNextPage: false, endCursor: nil}, nodes: nodes}
        answer = %{data: %{repository: %{pullRequests: page}}}
        Req.Test.json(conn, if(open?, do: Map.put(answer, :errors, errors), else: answer))
      end)

      options = [token: "synthetic", plug: {Req.Test, __MODULE__}]
      Client.pulls("example/repo", ~U[2026-12-10 08:00:00Z], options)
    end

    defp refusal(field, type \\ "FORBIDDEN") do
      path = ["repository", "pullRequests", "nodes", 0, "commits", "nodes", 0, "commit", field]
      %{type: type, path: path, message: "Resource not accessible: #{field}"}
    end

    test "only the checks: the pull requests stay, and the checks are not known" do
      assert {:ok, pulls} = refused([refusal("statusCheckRollup")])
      assert Enum.map(pulls, & &1["checks"]) == ["NOT_KNOWN", "SUCCESS", "NOT_KNOWN"]
      assert Enum.map(pulls, & &1["review"]) == ["APPROVED", "APPROVED", "APPROVED"]
    end

    test "another field, or another error, is an error with its text" do
      checks = refusal("statusCheckRollup")
      assert {:error, {:graphql, messages}} = refused([checks, refusal("oid")])
      assert "Resource not accessible: oid" in messages
      assert {:error, {:graphql, _}} = refused([refusal("statusCheckRollup", "INTERNAL")])
      assert {:error, {:graphql, ["Bad"]}} = refused([%{message: "Bad"}])
    end
  end

  describe "K53-AC4 GitHub refuses the project board" do
    @refused "Resource not accessible by personal access token"

    defp answer(nodes, errors) do
      page = %{pageInfo: %{hasNextPage: false, endCursor: nil}, nodes: nodes}
      repository = %{refs: %{nodes: [%{name: "v1.0.0"}]}, issues: page}

      Req.Test.stub(__MODULE__, fn conn ->
        Req.Test.json(conn, %{data: %{repository: repository}, errors: errors})
      end)

      Client.read("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})
    end

    defp no_board(index, path \\ ["projectItems", "nodes", 0]) do
      path = ["repository", "issues", "nodes", index | path]
      %{type: "FORBIDDEN", path: path, message: @refused}
    end

    test "the tickets stay, and the board is not known" do
      milestone = %{dueOn: "2027-02-01T00:00:00Z"}
      refused = Map.merge(issue_node(1), %{projectItems: %{nodes: [nil]}, milestone: milestone})
      none = Map.put(issue_node(2), :projectItems, nil)
      seen = issue_node(3)

      log =
        capture_log(fn ->
          assert {:ok, %{issues: [one, two, three], tags: ["v1.0.0"]}} =
                   answer([refused, none, seen], [no_board(0), no_board(1, ["projectItems"])])

          for issue <- [one, two] do
            assert issue.cycle == %{"source" => nil, "why" => "no_access"}
            assert {issue.board_status, issue.board_status_at, issue.priority} == {nil, nil, nil}
          end

          assert {one.title, one.due} == {"Synthetic 1", "2027-02-01"}
          assert three.board_status == "In Progress"
          assert %{"source" => "status", "current" => true} = three.cycle
        end)

      assert log =~ "example/repo"
      assert log =~ "some tickets (2)"
    end

    # Measured on a real answer: 50 refused boards, and the 50 errors name only two of the issues.
    test "the errors do not name each refused ticket" do
      nodes = for n <- 1..50, do: Map.put(issue_node(n), :projectItems, %{nodes: [nil]})
      errors = for n <- 1..50, do: no_board(if(rem(n, 2) == 0, do: 0, else: 5))

      capture_log(fn ->
        assert {:ok, %{issues: issues}} = answer(nodes, errors)
        assert length(issues) == 50
        assert Enum.uniq_by(issues, & &1.cycle) |> Enum.map(& &1.cycle["why"]) == ["no_access"]

        empty = Map.put(issue_node(51), :projectItems, %{nodes: []})
        assert {:ok, %{issues: [_, none]}} = answer([hd(nodes), empty], [no_board(0)])
        assert none.cycle["why"] == "no_board"
      end)
    end

    test "another refused field, or another error, is an error" do
      nodes = [Map.put(issue_node(1), :projectItems, %{nodes: [nil]})]
      assert {:error, {:graphql, _}} = answer(nodes, [no_board(0), no_board(0, ["comments"])])
      assert {:error, {:graphql, _}} = answer(nodes, [%{no_board(0) | type: "INTERNAL"}])
    end

    test "the statuses of the boards that GitHub allows" do
      error =
        &%{type: "FORBIDDEN", path: ["repository", "projectsV2", "nodes", &1], message: @refused}

      board = %{field: %{options: [%{name: "Todo"}]}}

      read = fn nodes, errors ->
        data = %{repository: %{projectsV2: %{nodes: nodes}}}
        Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{data: data, errors: errors}))
        Client.statuses("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})
      end

      assert read.([nil, board], [error.(0)]) == {:ok, ["Todo"]}
      # The setup says this error to the owner.
      assert read.([nil], [error.(0)]) == {:error, {:graphql, [@refused]}}
    end
  end

  test "K5-AC1 reads the closed tickets" do
    Req.Test.stub(__MODULE__, fn conn ->
      node = %{
        number: 9,
        title: "Old",
        url: "https://example.test/9",
        closedAt: "2026-12-20T10:00:00Z"
      }

      page = %{hasNextPage: false, endCursor: nil}
      Req.Test.json(conn, %{data: %{repository: %{issues: %{pageInfo: page, nodes: [node]}}}})
    end)

    assert {:ok, [%{"number" => 9, "title" => "Old", "closed_at" => "2026-12-20T10:00:00Z"}]} =
             Client.closed("example/repo", token: "synthetic", plug: {Req.Test, __MODULE__})
  end

  describe "one issue" do
    defp one!(found, more \\ %{}) do
      test = self()
      repository = %{refs: %{nodes: [%{name: "v1"}]}, issueOrPullRequest: found}

      Req.Test.stub(__MODULE__, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:request, Jason.decode!(body)})
        Req.Test.json(conn, Map.merge(%{data: %{repository: repository}}, more))
      end)

      Client.one("example/repo", 7, token: "synthetic", plug: {Req.Test, __MODULE__})
    end

    test "K55-AC11 open or closed, with one request for one repository" do
      open = Map.merge(issue_node(7), %{__typename: "Issue", state: "OPEN", closedAt: nil})
      assert {:ok, %{issue: issue, tags: ["v1"], closed_at: nil}} = one!(open)
      assert %{number: 7, board_status: "In Progress", comments: [%{body: "Note"}]} = issue
      assert_received {:request, %{"query" => query, "variables" => variables}}
      assert variables == %{"owner" => "example", "name" => "repo", "number" => 7}
      refute query =~ "mutation"
      refute_received {:request, _}

      closed = Map.merge(open, %{state: "CLOSED", closedAt: "2026-12-28T09:00:00Z"})
      assert {:ok, %{closed_at: ~U[2026-12-28 09:00:00Z]}} = one!(closed)
    end

    test "K55-AC13 a pull request gives a text, and a wrong number no ticket" do
      assert {:error, "7 is a pull request, and not a ticket"} =
               one!(%{__typename: "PullRequest"})

      error = %{
        type: "NOT_FOUND",
        path: ["repository", "issueOrPullRequest"],
        message: "Could not resolve to an issue or pull request with the number of 7."
      }

      assert one!(nil, %{errors: [error]}) == {:error, :not_found}
    end

    test "a board that the token cannot read does not hide the issue" do
      node = Map.merge(issue_node(7), %{__typename: "Issue", state: "OPEN", closedAt: nil})
      node = %{node | projectItems: %{nodes: [nil]}}
      path = ["repository", "issueOrPullRequest", "projectItems", "nodes", 0]
      error = %{type: "FORBIDDEN", path: path, message: "Resource not accessible"}

      capture_log(fn ->
        assert {:ok, %{issue: %{number: 7, board_status: nil}}} = one!(node, %{errors: [error]})
      end)
    end

    test "another error is an error" do
      error = %{type: "INTERNAL", path: ["repository"], message: "It broke"}
      assert {:error, _} = one!(nil, %{errors: [error]})
    end
  end
end
