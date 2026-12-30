defmodule Koba.OutboxQueueTest do
  @moduledoc "Each write of the outbox has a revision and the expected state of its destination (#141)."
  use Koba.DataCase, async: false

  alias Koba.Outbox.Queue

  setup do
    token = System.get_env("GITHUB_TOKEN")
    System.put_env("GITHUB_TOKEN", "synthetic")
    Application.put_env(:koba, :tracker_options, plug: {Req.Test, __MODULE__})
    Req.Test.set_req_test_to_shared()
    test = self()
    {:ok, board} = Agent.start_link(fn -> "Todo" end)

    # A board of GitHub with one issue. A mutation gets no answer, as after a lost connection.
    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      query = Jason.decode!(body)["query"]

      if query =~ "mutation" do
        send(test, :sent)
        Req.Test.transport_error(conn, :timeout)
      else
        Req.Test.json(conn, %{data: data(Agent.get(board, & &1))})
      end
    end)

    on_exit(fn ->
      Application.delete_env(:koba, :tracker_options)
      if token, do: System.put_env("GITHUB_TOKEN", token), else: System.delete_env("GITHUB_TOKEN")
    end)

    %{board: board}
  end

  defp data(status) do
    %{
      viewer: %{id: "u1", login: "synthetic"},
      repository: %{
        projectsV2: %{
          nodes: [
            %{
              id: "p1",
              closed: false,
              status: %{
                id: "f1",
                options: [
                  %{id: "o1", name: "Todo"},
                  %{id: "o2", name: "In Progress"},
                  %{id: "o3", name: "In Review"}
                ]
              },
              release: %{id: "f2", dataType: "TEXT"}
            }
          ]
        },
        issue: %{
          id: "i1",
          state: "OPEN",
          assignees: %{nodes: []},
          projectItems: %{
            nodes: [%{id: "t1", project: %{id: "p1"}, status: %{name: status}, release: nil}]
          }
        }
      }
    }
  end

  defp status! do
    {:ok, write} =
      Queue.add(%{
        key: "tracker:example/repo#7:status:in-progress",
        kind: "tracker",
        repository: "example/repo",
        ticket: "7",
        action: "status",
        payload: %{"status" => "In Progress"},
        again: true
      })

    write
  end

  test "a new write has the revision 1, and the first read gives its expected state" do
    write = status!()
    assert write.revision == 1

    write = Queue.advance(write)
    assert_received :sent
    assert %{"issue" => "OPEN", "status" => "Todo", "read_at" => "" <> _} = write.expected
    # The answer of the send did not arrive, so the entry waits for the next look.
    assert write.state == "pending"
  end

  test "a tracker that changed after the read is a conflict, and Koba sends nothing", %{
    board: board
  } do
    write = Queue.advance(status!())
    assert_received :sent

    # Another person moves the ticket before the second send.
    Agent.update(board, fn _ -> "In Review" end)
    write = Queue.advance(write)

    refute_received :sent
    assert write.state == "conflict"
    assert write.reason =~ "status was Todo, and it is In Review"

    # The owner accepts the new state, so the entry has a new revision and reads again.
    assert {:ok, %{revision: 2, expected: expected, state: "pending"}} = Queue.again(write.id)
    assert expected == %{}
    assert %{expected: %{"status" => "In Review"}} = Queue.advance(Queue.get(write.id))
    assert_received :sent
  end

  test "a write that the tracker already has also keeps its expected state", %{board: board} do
    for action <- ~w(assign unassign close release) do
      {:ok, write} =
        Queue.add(%{
          key: "tracker:example/repo#7:#{action}",
          kind: "tracker",
          repository: "example/repo",
          ticket: "7",
          action: action
        })

      assert %{expected: %{"read_at" => "" <> _} = expected} = Queue.advance(write)
      assert map_size(expected) > 1
    end

    # The account is not the assignee, so Koba has nothing to remove. The entry still says what Koba read.
    assert %{state: "delivered", expected: %{"issue" => "OPEN", "assigned" => false}} =
             Queue.by_key("tracker:example/repo#7:unassign")

    # The board already has the status. Koba sends nothing.
    assert_received :sent
    Agent.update(board, fn _ -> "In Progress" end)
    write = Queue.advance(status!())
    refute_received :sent
    assert write.state == "delivered"
    assert %{"issue" => "OPEN", "status" => "In Progress"} = write.expected
  end

  test "a new request for the same key has the next revision" do
    write = status!()
    {:ok, _} = Queue.finish(write.id)
    assert %{revision: 2, state: "pending"} = status!()
  end
end
