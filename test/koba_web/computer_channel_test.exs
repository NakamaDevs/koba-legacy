defmodule KobaWeb.ComputerChannelTest do
  @moduledoc "The messages on the server. See `docs/specs/k34-many-computers.md`."
  use Koba.DataCase, async: false

  import Phoenix.ChannelTest

  alias Koba.Computers
  alias Koba.Computers.Connections
  alias KobaWeb.ComputerSocket

  @endpoint KobaWeb.Endpoint
  @clone %{
    "folder" => "work/app",
    "repository" => nil,
    "branch" => "main",
    "changes" => 0,
    "last_commit_at" => nil,
    "worktrees" => [],
    "worktrees_outside" => 0
  }
  @state %{"id" => nil, "version" => "0.26.0", "rex" => "off", "clones" => [@clone]}

  setup do
    start_supervised!(Connections)
    # The end of a connection is also the end of its processes, and not of the test.
    Process.flag(:trap_exit, true)
    :ok
  end

  defp code!(name) do
    {:ok, code} = Computers.new_code(name, DateTime.utc_now())
    String.replace(code.text, "-", "")
  end

  defp computer!(name) do
    key = Koba.PrivateFile.random()
    hash = name |> code!() |> Computers.hash()
    {:ok, id} = Computers.add(hash, Computers.hash(key), DateTime.utc_now())
    {id, key}
  end

  defp connect!(secret) do
    {:ok, socket} = connect(ComputerSocket, %{}, connect_info: %{auth_token: secret})
    socket
  end

  defp join!(secret) do
    {:ok, _, socket} = secret |> connect!() |> subscribe_and_join("computer", %{})
    socket
  end

  test "K34-AC4 a removal between the connect and the join" do
    {id, key} = computer!("one")
    socket = connect!(key)
    Computers.remove(id)
    assert {:error, %{reason: "unknown_computer"}} = subscribe_and_join(socket, "computer", %{})
    assert Connections.list() == []
    assert connect(ComputerSocket, %{}, connect_info: %{auth_token: key}) == {:error, :unknown}
  end

  test "K34-AC4 a state after the removal saves nothing, and ends the connection" do
    {id, key} = computer!("one")
    socket = join!(key)
    channel = Process.monitor(socket.channel_pid)
    Repo.delete_all(Koba.Computers.Computer)
    push(socket, "state", @state)
    assert_receive {:DOWN, ^channel, _, _, {:shutdown, :gone}}
    assert Computers.get(id) == nil
    assert Repo.aggregate(Koba.Computers.State, :count) == 0
  end

  test "K34-AC14 a wrong message saves nothing, and the last good state stays" do
    {id, key} = computer!("one")
    {other, _key} = computer!("two")
    socket = join!(key)
    assert_reply push(socket, "state", @state), :ok
    before = Computers.get(id).state

    for {name, fields} <- [
          {"state", Map.put(@state, "computer", other)},
          {"state", %{@state | "clones" => [Map.put(@clone, "computer_id", other)]}},
          {"state", %{@state | "rex" => 1}},
          {"folder", %{"id" => "a", "clone" => %{@clone | "folder" => "/etc"}}},
          {"add", %{"key_hash" => String.duplicate("a", 64)}},
          {"refused", %{"id" => nil, "reason" => "<b>"}}
        ],
        do: assert_reply(push(socket, name, fields), :error, %{reason: "wrong_message"})

    assert_reply push(socket, "run", %{}), :error, %{reason: "unknown_message"}
    assert Computers.get(id).state == before
    assert Computers.get(other).state == nil
    assert length(Computers.list()) == 2

    clones = for number <- 1..2_000, do: %{@clone | "folder" => "work/#{number}"}
    assert_reply push(socket, "state", %{@state | "clones" => clones}), :ok, _, 5_000

    assert_reply push(socket, "folder", %{"id" => "a", "clone" => @clone}),
                 :error,
                 %{reason: "wrong_message"},
                 5_000

    assert length(Computers.get(id).state.clones) == 2_000
    assert_reply push(socket, "state", @state), :ok

    clone = %{@clone | "changes" => 4}
    assert_reply push(socket, "folder", %{"id" => "a", "clone" => clone}), :ok
    assert [%{"changes" => 4}] = Computers.get(id).state.clones
  end

  test "a connection with a code only adds a computer, one time" do
    code = code!("one")
    socket = join!(code)
    assert_reply push(socket, "state", @state), :error, %{reason: "wrong_message"}

    assert_reply push(socket, "refused", %{"id" => nil, "reason" => "file_error"}), :error, %{
      reason: "wrong_message"
    }

    assert Connections.list() == []

    assert_reply push(socket, "add", %{"key_hash" => String.duplicate("a", 64)}), :ok

    assert_reply push(socket, "add", %{"key_hash" => String.duplicate("b", 64)}), :error, %{
      reason: "refused"
    }

    assert [%{name: "one"}] = Computers.list()
    # The process has only the hash of the code.
    refute inspect(:sys.get_state(socket.channel_pid), limit: :infinity) =~ code
  end

  test "K34-AC18 the newer connection stays, and the older one hears it" do
    {id, key} = computer!("one")
    older = join!(key)
    channel = Process.monitor(older.channel_pid)
    newer = join!(key)
    assert_push "replaced", fields when fields == %{}
    assert_receive {:DOWN, ^channel, _, _, {:shutdown, :replaced}}
    assert Connections.list() == [id]
    assert_reply push(newer, "state", @state), :ok
    assert Computers.get(id).last_seen_at
  end
end
