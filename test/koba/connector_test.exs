defmodule Koba.ConnectorTest do
  @moduledoc """
  A server and invented computers, with real connections. See `docs/specs/k34-many-computers.md`.
  """
  # Not async: the processes of the connections share the database of the test.
  use Koba.DataCase, async: false

  import ExUnit.CaptureLog
  import Koba.ConnectorFixture

  alias Koba.{Computers, Connector}
  alias Koba.Computers.Connections

  setup {Koba.FolderFixture, :folder}

  setup do
    %{port: koba!()}
  end

  # Without a link, so that a test can see the end.
  defp loose!(computer, more \\ []) do
    {:ok, connector} = Connector.start(options(computer, more))
    on_exit(fn -> Process.exit(connector, :kill) end)
    Process.monitor(connector)
    connector
  end

  defp clone(id, index \\ 0), do: Enum.at(Computers.get(id).state.clones, index)

  # The connector waits up to 5 seconds for the answer of a server, and it answers nothing in this time. That
  # is also the normal limit of `:sys.get_state`, so a stalled network needs a longer one.
  defp state(connector), do: :sys.get_state(connector, 30_000)
  defp client(connector), do: state(connector).client

  # Waits until no read works or waits, and the server has the last one. A request can still be on its
  # way to the connector. The connector answers this message after it got all requests before it.
  defp settle(connector, id) do
    :ok = Connections.ask(id, "mark", %{id: "mark"})
    assert_receive {:computer_refused, ^id, "unknown_message"}, 5_000

    wait(fn ->
      now = state(connector)
      now.reading == nil and now.waiting == %{} and :state not in Map.values(now.sent)
    end)
  end

  defp channel(id), do: Connections |> :sys.get_state() |> Map.fetch!(id) |> elem(0)

  # Sends a raw frame of a server to the connector, and gives what the computer refused.
  defp raw(connector, text) do
    send(connector, {:frame, client(connector), text})
    assert_receive {:computer_refused, _id, reason}, 5_000
    reason
  end

  test "K34-AC1 two computers have their own state", context do
    one = computer!(context.tmp_dir, "one", context.port)
    two = computer!(context.tmp_dir, "two", context.port, 1)
    first = add!(one)
    second = add!(two)
    connect!(one, first)
    connect!(two, second)

    assert Enum.sort(Connections.list()) == Enum.sort([first, second])
    assert %{rex: "works", clones: [%{"folder" => "work/one"}]} = Computers.get(first).state
    assert %{rex: "off", clones: [%{"folder" => "work/two"}]} = Computers.get(second).state

    File.write!(Path.join(one.clone, "new.txt"), "x")
    :ok = Connections.ask(first, "read", %{id: "a"})
    wait(fn -> clone(first)["changes"] == 1 end)

    Koba.GitFixture.git!(one.clone, ["checkout", "-q", "-b", "feat/x"])
    :ok = Connections.ask(first, "read_folder", %{id: "b", folder: "work/one"})
    wait(fn -> clone(first)["branch"] == "feat/x" end)
    assert clone(second)["branch"] == "main"
  end

  test "K34-AC14 the connector does not send more clones than the server accepts", context do
    Computers.subscribe()
    one = computer!(context.tmp_dir, "one", context.port)
    id = add!(one)
    connector = connect!(one, id)
    settle(connector, id)
    [clone] = Computers.get(id).state.clones
    clone = Map.delete(clone, "read_at")
    clones = for n <- 1..2_001, do: %{clone | "folder" => "work/#{n}"}
    ref = make_ref()
    :sys.replace_state(connector, &%{&1 | reading: {%{ref: ref}, "many"}})

    log =
      capture_log(fn ->
        send(connector, {ref, {"state", %{"version" => "1", "rex" => "off", "clones" => clones}}})
        assert_receive {:computer_refused, ^id, "file_error"}, 5_000
      end)

    assert log =~ "too many clones"
  end

  test "K34-AC2 K34-AC3 an add makes a private key, and a refused one keeps the old key",
       context do
    one = computer!(context.tmp_dir, "one", context.port)
    add!(one)
    key = key(one)

    {:ok, code} = Computers.new_code("other", DateTime.utc_now())
    {:ok, _newer} = Computers.new_code("newer", DateTime.utc_now())

    for {wrong, reason} <- [{code.text, "does not know this code"}, {"short", "16 letters"}] do
      assert {:error, text} = Connector.add(wrong, options(one))
      assert text =~ reason
      refute text =~ wrong
    end

    assert key(one) == key

    assert Enum.sort(File.ls!(Path.join(one.home, ".koba"))) == [
             "connector-key",
             "connector.json"
           ]

    # A person can write the code with small letters and without the lines.
    {:ok, code} = Computers.new_code("again", DateTime.utc_now())
    typed = code.text |> String.downcase() |> String.replace("-", " ")
    assert Connector.add(" #{typed}\n", options(one)) == :ok
    assert key(one) != key

    File.chmod!(Path.join(one.home, ".koba/connector-key"), 0o644)
    assert {:error, {:shutdown, text}} = Connector.start(options(one))
    assert text =~ "another user"
  end

  test "K34-AC2 the answer of the server is lost, and the new key works", context do
    {port, network} = network!(context.port)
    one = computer!(context.tmp_dir, "one", port)
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    # The second message of the connector is `add`, and the network ends with the answer to it.
    cut(network, ~s("2","computer","phx_reply"))
    assert Connector.add(code.text, options(one)) == :ok
    assert Agent.get(network, & &1) == :was_cut
    assert [%{id: id}] = Computers.list()
    assert Computers.by_key(key(one)) == id
  end

  test "K34-AC17 a server that closes or does not answer has a clear text", context do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    one = computer!(context.tmp_dir, "one", port)

    # The system accepts the connection, and nobody answers.
    assert Connector.add("AAAA-AAAA-AAAA-AAAA", options(one)) ==
             {:error, "The server does not answer."}

    spawn_link(fn ->
      for _ <- 1..2 do
        {:ok, socket} = :gen_tcp.accept(listener)
        :gen_tcp.close(socket)
      end
    end)

    assert {:error, text} = Connector.add("AAAA-AAAA-AAAA-AAAA", options(one))
    refute text =~ "POSIX"
  end

  test "K34-AC4 a removed computer ends, and the other one stays", context do
    one = computer!(context.tmp_dir, "one", context.port)
    two = computer!(context.tmp_dir, "two", context.port)
    first = add!(one)
    second = add!(two)
    other = connect!(two, second)
    connector = loose!(one)
    wait(fn -> first in Connections.list() end)
    channel = Process.monitor(channel(first))
    client = client(other)

    Computers.remove(first)
    assert_receive {:DOWN, ^channel, _, _, _}, 1_000
    assert_receive {:DOWN, _, _, ^connector, {:shutdown, text}}, 5_000
    assert text =~ "does not know this computer"
    assert Connections.list() == [second]
    assert client(other) == client

    connector = loose!(one)
    assert_receive {:DOWN, _, _, ^connector, {:shutdown, _}}, 5_000
    assert Enum.map(Computers.list(), & &1.name) == ["two"]
  end

  test "K34-AC5 the computer comes back after a network without a close", context do
    {port, network} = network!(context.port)
    one = computer!(context.tmp_dir, "one", port)
    id = add!(one)
    connector = connect!(one, id, times: %{waits: [50, 100], beat: 150, answer: 300})
    before = Computers.get(id).state.read_at
    old = client(connector)

    # The connector sees it without an answer to its sign of life.
    capture_log(fn ->
      stall(network)
      wait(fn -> client(connector) != old end)
      # The server sees it after 30 seconds without a message, and here at once.
      Process.exit(:sys.get_state(channel(id)).transport_pid, :kill)
      wait(fn -> Connections.list() == [] end)
      assert %{last_seen_at: %DateTime{}, state: %{clones: [_]}} = Computers.get(id)
      File.write!(Path.join(one.clone, "new.txt"), "x")
      flow(network)
      wait(fn -> id in Connections.list() and clone(id)["changes"] == 1 end, 1_000)
    end)

    assert DateTime.after?(Computers.get(id).state.read_at, before)
    assert Process.alive?(connector)
  end

  test "K34-AC5 the computer comes back after a new start of the server", context do
    endpoint = &KobaWeb.Endpoint.call(&1, [])
    port = Koba.ApiFixture.server!(endpoint, :koba, Koba.ApiFixture.quiet_port!())
    one = computer!(context.tmp_dir, "one", port)
    id = add!(one)
    connector = connect!(one, id)
    before = Computers.get(id).state.read_at

    capture_log(fn ->
      stop_supervised!(:koba)
      wait(fn -> Connections.list() == [] end)
      Koba.ApiFixture.server!(endpoint, :koba, port)
      wait(fn -> DateTime.after?(Computers.get(id).state.read_at, before) end)
    end)

    assert Connections.list() == [id] and Process.alive?(connector)
  end

  test "K78-AC4 a lost client cancels the old read and confirms a new inventory", context do
    one = computer!(context.tmp_dir, "one", context.port)
    id = add!(one)
    connector = connect!(one, id, times: %{beat: 60_000, answer: 1_000, waits: [30]})
    Computers.subscribe()
    settle(connector, id)
    old = client(connector)
    before = Computers.get(id).state.read_at

    %{reading: {task, nil}} =
      :sys.replace_state(connector, fn state ->
        task = Task.async(fn -> receive do: (:end -> :ok) end)
        %{state | reading: {task, nil}}
      end)

    monitor = Process.monitor(task.pid)
    File.write!(Path.join(one.clone, "new.txt"), "x")

    capture_log(fn ->
      Process.exit(old, :kill)
      assert_receive {:DOWN, ^monitor, :process, _, _}, 1_000
      wait(fn -> client(connector) not in [nil, old] and clone(id)["changes"] == 1 end, 150)
      settle(connector, id)
    end)

    assert DateTime.after?(Computers.get(id).state.read_at, before)
    assert %{kind: :connection, failures: 1, at: %DateTime{}} = state(connector).last_recovery
    new = client(connector)
    send(connector, {:closed, old})
    send(connector, {:check, old, 1})
    send(connector, {task.ref, {:error, "read_failed"}})
    assert client(connector) == new
    assert state(connector).tries == 0
  end

  test "K78-AC4 a missing inventory reply is detected even with a working heartbeat", context do
    {port, network} = network!(context.port)
    one = computer!(context.tmp_dir, "one", port)
    id = add!(one)
    connector = connect!(one, id, times: %{beat: 100, answer: 2_000, waits: [30]})
    Computers.subscribe()
    settle(connector, id)
    old = client(connector)
    wait(fn -> Enum.all?(state(connector).sent, fn {_, kind} -> kind == :beat end) end)
    drop_reply(network, ~s("computer","phx_reply"))
    send(connector, :tick)
    wait(fn -> Agent.get(network, & &1) == :dropped end)

    {ref, :state} =
      wait(fn -> Enum.find(state(connector).sent, fn {_, kind} -> kind == :state end) end)

    wait(
      fn ->
        now = state(connector)

        now.client == old and now.sent[ref] == :state and now.ref > String.to_integer(ref) and
          not Map.has_key?(now.sent, to_string(String.to_integer(ref) + 1))
      end,
      70
    )

    wait(fn -> client(connector) not in [old, nil] and state(connector).tries == 0 end, 250)
    assert id in Connections.list()
  end

  test "K78-AC4 a missing join reply cannot leave a silent connector online", context do
    {port, network} = network!(context.port)
    one = computer!(context.tmp_dir, "one", port)
    id = add!(one)
    drop_reply(network, ~s("computer","phx_reply"))
    connector = connect!(one, id, times: %{beat: 100, answer: 400, waits: [30]})
    wait(fn -> state(connector).last_recovery end)
    assert Agent.get(network, & &1) == :dropped
    assert state(connector).last_recovery.kind == :connection
    assert state(connector).joined
    assert File.read!(Path.join(one.home, "starts")) == "server status --autostart=false\n"
  end

  test "K78-AC5 two failed local reads allow only one retry before the next tick", context do
    one = computer!(context.tmp_dir, "one", context.port)
    id = add!(one)
    connector = connect!(one, id, times: %{beat: 60_000, answer: 1_000, waits: [40]})
    Computers.subscribe()
    settle(connector, id)
    before = Computers.get(id).state.read_at
    starts = Path.join(one.home, "starts")
    File.write!(one.program, "#!/bin/sh\necho read >> #{starts}\nexec sleep 5\n")
    File.write!(starts, "")
    send(connector, :tick)

    for read <- 1..2 do
      wait(fn -> length(String.split(File.read!(starts), "\n", trim: true)) == read end)
      {task, nil} = state(connector).reading
      send(connector, {:limit, task.ref})
      assert_receive {:computer_refused, ^id, "read_failed"}, 2_000
    end

    refute_receive {:computer_refused, ^id, "read_failed"}, 350
    assert state(connector).read_retry == :spent
    assert File.read!(starts) == "read\nread\n"
    assert Computers.get(id).state.read_at == before
    assert id in Connections.list()
  end

  test "K34-AC6 the computer refuses each other message, and stays connected", context do
    one = computer!(context.tmp_dir, "one", context.port)
    id = add!(one)
    connector = connect!(one, id)
    client = client(connector)
    starts = File.read!(Path.join(one.home, "starts"))
    Computers.subscribe()

    # Through the real server, which does not check its own messages.
    for {name, fields, reason} <- [
          {"run", %{id: "a", command: "touch /tmp/x"}, "unknown_message"},
          {"start", %{}, "unknown_message"},
          {"read", %{}, "wrong_message"},
          {"read", %{id: "a", command: "x"}, "wrong_message"},
          {"read_folder", %{id: "a", folder: 1}, "wrong_message"},
          {"read_folder", %{id: "a", folder: String.duplicate("a", 17_000)}, "wrong_message"},
          {"read", %{id: "a", more: String.duplicate("a", 100_000)}, "wrong_message"}
        ] do
      :ok = Connections.ask(id, name, fields)
      assert_receive {:computer_refused, ^id, ^reason}, 5_000
    end

    for text <- ["", "{", "[]", "{}", "null", nil, <<255>>, ~s([null,null,"computer","read"])],
        do: assert(raw(connector, text) == "wrong_message")

    assert raw(connector, ~s([null,null,"other","read",{"id":"a"}])) == "unknown_message"

    # The next correct message works on the same connection, and only it started a program.
    assert File.read!(Path.join(one.home, "starts")) == starts
    :ok = Connections.ask(id, "read", %{id: "a"})
    wait(fn -> File.read!(Path.join(one.home, "starts")) == starts <> starts end)
    assert client(connector) == client
  end

  test "K34-AC7 K34-AC8 the file of the computer decides, and no message changes it", context do
    one = computer!(context.tmp_dir, "one", context.port)
    Koba.GitFixture.repository!(Path.join(one.home, "more/two"), "git@github.com:Example/two.git")
    all = [%{name: "work", path: "~/projects"}, %{name: "more", path: "~/more"}]
    settings!(one, context.port, all)
    bytes = File.read!(one.file)
    id = add!(one)
    connector = connect!(one, id)
    Computers.subscribe()
    assert Enum.map(Computers.get(id).state.clones, & &1["folder"]) == ["work/one", "more/two"]

    for folder <- ["secret", "/etc", "work/../more/two", one.clone] do
      :ok = Connections.ask(id, "read_folder", %{id: "a", folder: folder})
      assert_receive {:computer_refused, ^id, "unknown_folder"}, 5_000
    end

    :ok = Connections.ask(id, "read", %{id: "a"})
    :ok = Connections.ask(id, "read_folder", %{id: "a", folder: "work/one"})
    :ok = Connections.ask(id, "write", %{id: "a", folders: all})
    assert_receive {:computer_refused, ^id, "unknown_message"}, 5_000
    assert File.read!(one.file) == bytes

    settings!(one, context.port)
    :ok = Connections.ask(id, "read", %{id: "a"})
    settle(connector, id)
    assert length(Computers.get(id).state.clones) == 1
    read_at = Computers.get(id).state.read_at

    assert capture_log(fn ->
             File.write!(one.file, "{")
             :ok = Connections.ask(id, "read", %{id: "a"})
             assert_receive {:computer_refused, ^id, "file_error"}, 5_000
             settings!(one, context.port)
             File.chmod!(one.file, 0o666)
             :ok = Connections.ask(id, "read_folder", %{id: "a", folder: "work/one"})
             assert_receive {:computer_refused, ^id, "file_error"}, 5_000
           end) =~ "another user can write it"

    assert Computers.get(id).state.read_at == read_at
    assert {:error, {:shutdown, _}} = Connector.start(options(one))
  end

  test "a read that takes too long or fails gets an answer, and the next one works", context do
    one = computer!(context.tmp_dir, "one", context.port)
    id = add!(one)
    connector = connect!(one, id, times: %{waits: [50], beat: 60_000, read: 2_000})
    Computers.subscribe()
    program = File.read!(one.program)

    log =
      capture_log(fn ->
        File.write!(one.program, "#!/bin/sh\nexec sleep 60\n")
        :ok = Connections.ask(id, "read", %{id: "a"})
        # This one waits, and then works.
        :ok = Connections.ask(id, "read_folder", %{id: "b", folder: "work/one"})
        assert_receive {:computer_refused, ^id, "read_failed"}, 10_000
        settle(connector, id)

        :ok = Connections.ask(id, "read", %{id: "c"})
        wait(fn -> state(connector).reading end)
        {task, _id} = state(connector).reading
        Process.exit(task.pid, :kill)
        assert_receive {:computer_refused, ^id, "read_failed"}, 10_000
      end)

    assert log =~ "took too long"
    assert log =~ "A read of the folders failed"
    File.write!(one.program, program)
    File.write!(Path.join(one.clone, "new.txt"), "x")
    :ok = Connections.ask(id, "read", %{id: "d"})
    wait(fn -> clone(id)["changes"] == 1 end)
  end

  test "K34-AC7 a name in skip that is missing gives a warning", context do
    one = computer!(context.tmp_dir, "one", context.port)
    add!(one)
    settings!(one, context.port, [%{name: "work", path: "~/projects", skip: ["one", "typo"]}])
    log = capture_log(fn -> loose!(one) end)
    assert log =~ "The folder typo in skip of connector.json is missing"
    refute log =~ "The folder one"
  end

  test "K34-AC10 no code and no key is in a log, also after an error in each process", context do
    level = Logger.level()
    on_exit(fn -> Logger.configure(level: level) end)
    one = computer!(context.tmp_dir, "one", context.port)
    {:ok, code} = Computers.new_code("one", DateTime.utc_now())
    test = self()

    log =
      capture_log([level: :debug], fn ->
        Logger.configure(level: :debug)
        assert Connector.add(code.text, options(one)) == :ok
        id = Computers.by_key(key(one))
        connector = loose!(one)
        wait(fn -> id in Connections.list() and Computers.get(id).state end)

        # Each process gets something that it does not know.
        channel = channel(id)
        socket = :sys.get_state(channel).transport_pid
        send(channel, :unknown)
        wait(fn -> not Process.alive?(channel) end)
        wait(fn -> id in Connections.list() end)
        send(socket, {:socket_push, :unknown, :unknown})
        old = client(connector)
        WebSockex.cast(old, :unknown)
        wait(fn -> client(connector) not in [nil, old] end)
        GenServer.cast(connector, :unknown)
        assert_receive {:DOWN, _, _, ^connector, _}, 5_000

        # A wrong key, and a used code.
        send(test, {:key, key(one)})
        File.write!(Path.join(one.home, ".koba/connector-key"), Koba.PrivateFile.random())
        send(test, {:wrong, key(one)})
        connector = loose!(one)
        assert_receive {:DOWN, _, _, ^connector, {:shutdown, _}}, 5_000
        assert {:error, _} = Connector.add(code.text, options(one))
      end)

    assert_received {:key, key}
    assert_received {:wrong, wrong}
    assert log =~ "FunctionClauseError" or log =~ "no function clause"

    for secret <- [key, wrong, code.text, String.replace(code.text, "-", "")],
        form <- [secret, Base.encode64(secret, padding: false)],
        do: refute(log =~ form)
  end

  test "K34-AC12 the server only reads", context do
    one = computer!(context.tmp_dir, "one", context.port)

    files = fn ->
      for path <- Path.wildcard(one.home <> "/projects/**", match_dot: true),
          File.regular?(path),
          into: %{},
          do: {path, {File.read!(path), File.stat!(path).mtime}}
    end

    before = files.()
    id = add!(one)
    connect!(one, id)
    Computers.subscribe()
    :ok = Connections.ask(id, "read", %{id: "a"})
    :ok = Connections.ask(id, "read_folder", %{id: "a", folder: "work/one"})
    :ok = Connections.ask(id, "stop", %{id: "a"})
    assert_receive {:computer_refused, ^id, "unknown_message"}, 5_000
    for _ <- 1..2, do: assert_receive(:computers_changed, 5_000)

    assert files.() == before
    starts = one.home |> Path.join("starts") |> File.read!() |> String.split("\n", trim: true)
    assert Enum.uniq(starts) == ["server status --autostart=false"]
  end

  describe "with a certificate" do
    setup context do
      # An invented authority, and a certificate for `localhost`.
      name = {:Extension, {2, 5, 29, 17}, false, [dNSName: ~c"localhost"]}
      kind = [key: {:namedCurve, :secp256r1}, digest: :sha256]
      side = %{root: kind, intermediates: [], peer: kind}
      server = %{side | peer: [extensions: [name]] ++ kind}
      data = :public_key.pkix_test_data(%{server_chain: server, client_chain: side})
      test = self()

      plug = fn conn ->
        send(test, {:request, conn.req_headers})
        KobaWeb.Endpoint.call(conn, [])
      end

      options =
        [plug: {Koba.ApiFixture, plug}, scheme: :https, ip: {127, 0, 0, 1}, port: 0] ++
          [startup_log: false, thousand_island_options: [transport_options: data.server_config]]

      server = start_supervised!({Bandit, options}, id: :https)
      {:ok, {_address, port}} = ThousandIsland.listener_info(server)
      one = computer!(context.tmp_dir, "one", "https://localhost:#{port}")
      %{one: one, https: port, cacerts: data.client_config[:cacerts]}
    end

    test "K34-AC17 a correct one works", context do
      {:ok, code} = Computers.new_code("one", DateTime.utc_now())

      assert Connector.add(code.text, options(context.one, cacerts: context.cacerts)) == :ok
      assert_received {:request, _headers}
    end

    test "K34-AC17 a wrong one gets no code and no key", context do
      {:ok, code} = Computers.new_code("one", DateTime.utc_now())

      capture_log(fn ->
        # This computer does not know the authority.
        assert {:error, text} = Connector.add(code.text, options(context.one))
        assert text =~ "certificate"

        # The name is another one.
        settings!(context.one, "https://127.0.0.1:#{context.https}")
        options = options(context.one, cacerts: context.cacerts)
        assert {:error, text} = Connector.add(code.text, options)
        assert text =~ "certificate"

        # Not this computer, and without encryption.
        settings!(context.one, "http://koba.example.test")
        assert {:error, text} = Connector.add(code.text, options)
        assert text =~ "https://"
      end)

      refute_received {:request, _headers}
      refute File.exists?(Path.join(context.one.home, ".koba/connector-key"))
    end
  end

  test "K34-AC18 the newer of two connectors stays", context do
    one = computer!(context.tmp_dir, "one", context.port)
    id = add!(one)
    older = loose!(one)
    wait(fn -> id in Connections.list() end)
    newer = connect!(one, id)
    assert_receive {:DOWN, _, _, ^older, {:shutdown, text}}, 5_000
    assert text =~ "Another connector"

    client = client(newer)
    # Some signs of life later, nothing changed.
    ref = state(newer).ref
    wait(fn -> state(newer).ref > ref + 2 end)
    assert client(newer) == client and Connections.list() == [id]
  end
end
