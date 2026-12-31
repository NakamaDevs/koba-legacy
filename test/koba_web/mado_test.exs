defmodule KobaWeb.MadoTest do
  @moduledoc """
  The interface Mado through its real socket, on a real server on a free port. Each press goes to the test
  database, and nothing is simulated. See `docs/specs/k102-mado-a2ui.md`.
  """
  use Koba.DataCase, async: false

  import Koba.AgentFixture, only: [agents!: 0]
  import Koba.ApiFixture

  alias Koba.Mado.{Conversation, Entry}
  alias Koba.{Notices, Repo, Work}
  alias Koba.Work.QueueLine

  @markdown "**Bold** <script>alert(1)</script> [link](https://example.test) # title"

  defmodule Client do
    @moduledoc false
    use WebSockex

    def start(port, origin) do
      WebSockex.start("ws://127.0.0.1:#{port}/mado/socket", __MODULE__, self(),
        extra_headers: [{"origin", origin}]
      )
    end

    def handle_frame({:text, text}, test) do
      send(test, {:frames, Jason.decode!(text)})
      {:ok, test}
    end

    def handle_frame(_frame, test), do: {:ok, test}
  end

  setup do
    start_supervised!(Koba.Jido)
    start_supervised!(Koba.Computers.Connections)
    root = agents!()
    issues = [issue(1), issue(2), issue(4, title: @markdown)]
    tracker!(issues)
    start_supervised!(Koba.Observer.One)
    observe!(issues)
    port = server!()
    %{port: port, root: root}
  end

  ## The client of the test: it keeps what a real client keeps

  defp connect!(port) do
    {:ok, client} = Client.start(port, "http://127.0.0.1:#{port}")
    on_exit(fn -> Process.exit(client, :kill) end)
    %{client: client, screens: %{}, data: %{}, created: [], deleted: []}
  end

  # A new value of a path replaces what the client wrote below it.
  defp take(ui, messages) do
    Enum.reduce(messages, ui, fn
      %{"version" => "1.0", "createSurface" => %{"surfaceId" => id}}, ui ->
        %{ui | created: ui.created ++ [id]}

      %{"deleteSurface" => %{"surfaceId" => id}}, ui ->
        %{ui | deleted: ui.deleted ++ [id], screens: Map.delete(ui.screens, id)}

      %{"updateComponents" => %{"surfaceId" => id, "components" => components}}, ui ->
        put_in(ui.screens[id], components)

      %{"updateDataModel" => %{"surfaceId" => id, "path" => path, "value" => value}}, ui ->
        below =
          for {{^id, other}, _} <- ui.data,
              String.starts_with?(other, path <> "/"),
              do: {id, other}

        put_in(%{ui | data: Map.drop(ui.data, below)}.data[{id, path}], value)
    end)
  end

  # Reads messages until the condition is true. It has no fixed wait.
  defp await(ui, condition, left \\ 100) do
    if condition.(ui) do
      ui
    else
      if left == 0, do: flunk("The screen did not come. It has: #{inspect(texts(ui, "tell"))}")

      receive do
        {:frames, messages} -> ui |> take(messages) |> await(condition, left - 1)
      after
        10_000 -> flunk("No message came. The screen has: #{inspect(texts(ui, "tell"))}")
      end
    end
  end

  defp texts(ui, surface),
    do: for(%{"component" => "PlainText", "text" => text} <- ui.screens[surface] || [], do: text)

  defp says?(ui, surface, part), do: Enum.any?(texts(ui, surface), &(&1 =~ part))
  defp says(ui, surface, part), do: await(ui, &says?(&1, surface, part))

  defp press(ui, surface, name, context) do
    message = %{
      "version" => "1.0",
      "action" => %{"name" => name, "surfaceId" => surface, "context" => context}
    }

    :ok = WebSockex.send_frame(ui.client, {:text, Jason.encode!(%{"messages" => [message]})})
    ui
  end

  # Presses the last button with this label, with the values of the data model that it binds.
  defp click(ui, surface, label) do
    components = ui.screens[surface]
    by_id = Map.new(components, &{&1["id"], &1})

    button =
      components
      |> Enum.filter(&(&1["component"] == "Button" and by_id[&1["child"]]["text"] == label))
      |> List.last() || flunk("No button #{label} in #{inspect(texts(ui, surface))}")

    %{"name" => name, "context" => context} = button["action"]["event"]

    context =
      Map.new(context, fn
        {key, %{"@path" => path}} -> {key, value(ui, surface, path)}
        pair -> pair
      end)

    press(ui, surface, name, context)
  end

  # A path of the data model, also inside a value that the server sent for a path above it.
  defp value(ui, surface, path) do
    parent = String.replace(path, ~r{/[^/]+\z}, "")
    inside = ui.data[{surface, parent}]

    cond do
      is_map_key(ui.data, {surface, path}) -> ui.data[{surface, path}]
      is_map(inside) -> inside[String.replace_prefix(path, parent <> "/", "")] || ""
      true -> ""
    end
  end

  defp type(ui, surface, path, text), do: put_in(ui.data[{surface, path}], text)

  defp tell(ui, words),
    do: ui |> type("tell", "/request/text", words) |> click("tell", "Tell Koba")

  defp home!(port),
    do:
      port |> connect!() |> says("tell", "What do you want done?") |> says("timeline", "Timeline")

  ## The access

  defp status(port, changes) do
    headers =
      %{
        "host" => "127.0.0.1:#{port}",
        "origin" => "http://127.0.0.1:#{port}",
        "connection" => "Upgrade",
        "upgrade" => "websocket",
        "sec-websocket-version" => "13",
        "sec-websocket-key" => Base.encode64("0123456789abcdef")
      }
      |> Map.merge(changes)
      |> Map.reject(fn {_name, value} -> value == nil end)

    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    lines = for {name, value} <- headers, do: "#{name}: #{value}\r\n"
    :ok = :gen_tcp.send(socket, ["GET /mado/socket HTTP/1.1\r\n", lines, "\r\n"])
    {:ok, "HTTP/1.1 " <> <<status::binary-3>> <> _} = :gen_tcp.recv(socket, 0, 5_000)
    :gen_tcp.close(socket)
    String.to_integer(status)
  end

  test "K102-AC1 only a page of this Koba on this computer connects", %{port: port} do
    assert status(port, %{}) == 101

    assert status(port, %{"host" => "localhost:#{port}", "origin" => "http://localhost:#{port}"}) ==
             101

    for changes <- [
          %{"origin" => "https://example.test"},
          %{"origin" => "http://127.0.0.1:1"},
          %{"origin" => "null"},
          %{"origin" => nil},
          %{"host" => "koba.example.test"},
          %{"x-forwarded-for" => "192.0.2.1"},
          %{"tailscale-user-login" => "owner@example.test"}
        ],
        do: assert(status(port, changes) == 403, inspect(changes))

    conn =
      Plug.Test.conn("GET", "/mado/socket")
      |> Map.merge(%{host: "127.0.0.1", remote_ip: {192, 0, 2, 1}})

    assert KobaWeb.Endpoint.call(conn, []).status == 403
  end

  test "K102-AC2 the folder of the client is at /mado" do
    for path <- ["/mado", "/mado/", "/mado/index.html"] do
      conn =
        Plug.Test.conn("GET", path) |> Map.put(:host, "127.0.0.1") |> KobaWeb.Endpoint.call([])

      assert conn.status == 200
      assert conn.resp_body =~ "Mado"
    end

    conn =
      Plug.Test.conn("GET", "/mado/no-file.js")
      |> Map.put(:host, "127.0.0.1")
      |> KobaWeb.Endpoint.call([])

    assert conn.status == 404
  end

  ## The surfaces

  test "K102-AC3 Home has the two regions, with components of the catalog only", %{port: port} do
    ui = home!(port)
    assert ui.created == ["tell", "timeline"]
    assert ui.data[{"tell", "/request/text"}] == ""

    for surface <- ["tell", "timeline"], component <- ui.screens[surface] do
      assert component["id"] =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/

      assert component["component"] in ~w(Column Row Card Button TextField Divider PlainText StepProgress)
    end

    assert Enum.any?(ui.screens["tell"], &(&1["id"] == "root"))
    assert says?(ui, "tell", "No conversation yet.")
  end

  test "K102-AC4 a text of a ticket, an agent, or a notification is plain text, and the regions follow Koba",
       %{port: port} do
    run = run!(4, [title: @markdown, mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run, %{"question" => @markdown})
    ui = home!(port) |> says("timeline", "Step 7")

    question = Enum.find(ui.screens["timeline"], &(&1["text"] == @markdown))
    assert question["component"] == "PlainText"
    refute Enum.any?(ui.screens["timeline"], &(&1["component"] == "Text"))
    assert says?(ui, "timeline", "example/repo #4")
    assert says?(ui, "timeline", "Question")
    assert says?(ui, "timeline", "JSON")

    # A notification comes while the page is open.
    Notices.stopped(Work.get(run.id), "failed", @markdown, "mado-test")
    ui = says(ui, "timeline", "Notification")
    assert Enum.all?(ui.screens["timeline"], &(&1["component"] != "Text"))
  end

  test "K102-AC4 a question that only the page can answer has no button here", %{port: port} do
    run = run!(4, [mode: "steps", state: "waits"], [{12, "program", "returned", []}])
    ask!(run, %{"reason" => "koba:control"})

    ui =
      home!(port)
      |> says("timeline", "Answer it on the page of the ticket: /tickets/example/repo/4")

    labels = for %{"component" => "Button", "child" => child} <- ui.screens["timeline"], do: child
    refute Enum.any?(ui.screens["timeline"], &(&1["id"] in labels and &1["text"] in ~w(JSON CSV)))

    [question] = Koba.Api.Answer.questions().questions
    press(ui, "timeline", "answer", %{"question" => question.id, "answer" => "JSON"})
    says(ui, "tell", "Koba does not have this question or this answer now.")
    assert Repo.aggregate(Conversation, :count) == 0
  end

  ## The words of the owner

  test "K102-AC5 K102-AC11 words give a proposal, and only Do it changes Koba", %{port: port} do
    ui =
      home!(port)
      |> tell("agrega el #1 de example/repo a la cola")
      |> says("tell", "I will do this")

    assert says?(ui, "tell", "queue_add example/repo #1")
    assert says?(ui, "tell", "Adds a ticket at the end of the queue")
    assert Repo.aggregate(QueueLine, :count) == 0
    assert ui.data[{"tell", "/request/text"}] == ""

    ui = ui |> click("tell", "Do it") |> says("tell", "queue_add example/repo #1: done.")
    assert %QueueLine{repository: "example/repo", number: "1"} = Repo.one(QueueLine)

    # The timeline has the result, with the way to the conversation.
    ui = says(ui, "timeline", "queue_add example/repo #1: done.")
    assert says?(ui, "timeline", "Done")
    assert Enum.any?(texts(ui, "timeline"), &(&1 == "Open the conversation"))

    # The database has the conversation in its order, with its ticket.
    conversation = Conversation |> Repo.one() |> Repo.preload(:entries)
    assert %{state: "open", repository: "example/repo", number: "1"} = conversation
    assert Enum.map(conversation.entries, & &1.kind) == ~w(words proposal press result)

    # More words in the conversation use its ticket.
    path = "/talk/c#{conversation.id}"

    ui =
      ui
      |> type("tell", path, "stop")
      |> click("tell", "Send")
      |> says("tell", "stop example/repo #1")

    ui = ui |> click("tell", "Do it") |> says("tell", "no_run: This ticket has no active run.")
    assert says(ui, "timeline", "Refused")
    assert Repo.aggregate(QueueLine, :count) == 1

    # Another device gets the same conversation.
    other = home!(port) |> says("tell", "agrega el #1 de example/repo a la cola")
    assert says?(other, "tell", "Koba refused")
  end

  test "K102-AC6 two tickets with one number are two buttons", %{port: port} do
    observe!("example/other", [issue(1)])

    ui =
      home!(port) |> tell("add #1 to the queue") |> says("tell", "More than one ticket matches")

    ui = ui |> click("tell", "queue_add example/other #1") |> says("tell", "I will do this")
    assert Repo.aggregate(QueueLine, :count) == 0
    assert says?(ui, "tell", "example/other")
  end

  test "K102-AC5 the status only reads, and its conversation ends", %{port: port} do
    home!(port) |> tell("status") |> says("tell", "0 questions wait for you")
    assert %{state: "closed"} = Repo.one(Conversation)
  end

  test "K102-AC8 a press on an answer of a question answers nothing that Koba does not have", %{
    port: port
  } do
    run = run!(2, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run)
    [question] = Koba.Api.Answer.questions().questions
    ui = home!(port) |> says("timeline", "CSV")

    press(ui, "timeline", "answer", %{"question" => question.id, "answer" => "XML"})
    says(ui, "tell", "Koba does not have this question or this answer now.")
    assert Koba.Work.Questions.get(question.id).state == "open"
  end

  test "K102-AC8 K102-AC9 a conversation has the answer, the steps, and the questions of its run, and it ends with the run",
       %{port: port} do
    run = run!(2, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run)
    [question] = Koba.Work.Questions.open(run)
    ui = home!(port) |> says("timeline", "CSV")

    # The press answers the real question, and the run goes on.
    ui = ui |> click("timeline", "CSV") |> says("tell", "Koba did")
    assert %{state: "answered", answer: "CSV"} = Koba.Work.Questions.get(question.id)
    assert says?(ui, "tell", "Answer: CSV")
    conversation = Repo.one(Conversation)
    assert %{repository: "example/repo", number: "2", run_id: run_id} = conversation
    assert run_id == run.id

    # The steps and the next question of the run come into the conversation.
    ui =
      ui
      |> says("tell", "Step 8")
      |> says("tell", "You answered")
      |> says("tell", "May Koba go on with step 8?")
      |> await(&("Go on" in texts(&1, "tell")))

    assert says?(ui, "tell", "Step started")
    assert says?(ui, "tell", "The agent asks")
    assert Enum.any?(ui.screens["tell"], &(&1["component"] == "StepProgress"))
    assert "Go on" in texts(ui, "tell")

    # More words in the conversation stop the run, and the conversation ends with it.
    path = "/talk/c#{conversation.id}"

    ui =
      ui
      |> type("tell", path, "detén")
      |> click("tell", "Send")
      |> says("tell", "stop example/repo #2.")

    ui |> click("tell", "Do it") |> says("tell", "The run ended: stopped.")
    assert %{state: "closed"} = Repo.one(Conversation)
    assert Work.get(run.id).finished_at

    assert Enum.map(Repo.all(from(e in Entry, order_by: e.id)), & &1.kind) ==
             ~w(words press result words proposal press result end)
  end

  ## More

  test "K102-AC12 More lists each action and each page, and a search makes the list short", %{
    port: port
  } do
    ui =
      home!(port) |> click("tell", "More") |> says("more", "More: all actions and pages of Koba")

    assert "more" in ui.created
    labels = texts(ui, "more")

    for name <- Koba.Api.Actions.names() ++ Koba.Api.Pages.names(),
        do: assert(name in labels, name)

    assert says?(ui, "more", "Queue (")

    ui =
      ui
      |> type("more", "/more/search", "highest cost")
      |> click("more", "Search")
      |> says("more", "Queue (1)")

    assert "queue_cost" in texts(ui, "more")
    refute "queue_add" in texts(ui, "more")

    ui = ui |> click("more", "Back") |> await(&("more" in &1.deleted))
    assert ui.screens["more"] == nil
  end

  test "K102-AC13 an action has a form from its fields, and Do it runs it", %{port: port} do
    ui = home!(port) |> click("tell", "More") |> says("more", "Queue (")
    ui = ui |> click("more", "queue_cost") |> says("more", "Back to More")

    labels = for %{"component" => "TextField", "label" => label} <- ui.screens["more"], do: label
    assert ["dollars (needed): Dollars at API prices for one day."] = labels

    # A wrong value gets the real error.
    ui = ui |> type("more", "/form/dollars", "many") |> click("more", "Do it")
    ui = says(ui, "more", "Koba did not do it. wrong_arguments: Koba cannot use dollars.")
    assert Work.setting().day_cost == nil

    ui =
      ui
      |> type("more", "/form/dollars", "12.5")
      |> click("more", "Do it")
      |> says("more", "Koba did it: queue_cost.")

    assert Work.setting().day_cost == 12.5
    assert says?(ui, "more", "12.5")
    says(ui, "timeline", "queue_cost: done.")
  end

  test "K102-AC10 an action that Koba does not have is refused", %{port: port} do
    ui = home!(port)
    press(ui, "more", "run_action", %{"name" => "format_disk", "f_path" => "/"})
    says(ui, "tell", "wrong_arguments: Koba does not know this action.")

    assert [%Entry{kind: "refused"}] =
             Repo.all(from(e in Entry, where: e.kind in ~w(result refused)))
  end

  test "K102-AC14 a page is a surface of its data, without a screen of its own", %{port: port} do
    run = run!(4, [], [{7, "claude", "working", []}])
    Notices.stopped(Work.get(run.id), "failed", @markdown, "mado-test")

    ui = home!(port) |> click("tell", "More") |> says("more", "Pages (")
    ui = ui |> click("more", "notifications") |> says("more", "Koba read the page notifications")
    assert says?(ui, "more", "notifications (1)")
    assert Enum.all?(ui.screens["more"], &(&1["component"] != "Text"))

    # A page that needs fields asks for them first.
    ui = ui |> click("more", "Back to More") |> says("more", "Pages (")
    ui = ui |> click("more", "ticket") |> says("more", "Page ticket")

    ui =
      ui |> type("more", "/form/repository", "example/repo") |> type("more", "/form/number", "4")

    ui |> click("more", "Read") |> says("more", "Koba read the page ticket")
  end

  ## The model

  test "K102-AC10 the choice of a model is refused when Koba has no such action", %{port: port} do
    Application.put_env(:koba, :mado_model, fn _words, _history ->
      {:ok, %{"action" => "format_disk", "fields" => %{}}}
    end)

    on_exit(fn -> Application.put_env(:koba, :mado_model, false) end)

    ui =
      home!(port)
      |> tell("make everything better")
      |> says("tell", "I did not understand. Here is More.")

    assert says?(ui, "tell", "A model named an action or a field that Koba does not have.")
    ui = await(ui, &(&1.data[{"more", "/more/search"}] == "make everything better"))
    assert "more" in ui.created
  end

  test "K102-AC10 the model of the subscription selects an action, and the owner still decides",
       %{port: port, root: root} do
    Application.delete_env(:koba, :mado_model)
    on_exit(fn -> Application.put_env(:koba, :mado_model, false) end)

    answer = %{
      "structured_output" => %{"action" => "queue_pause", "fields" => %{}},
      "total_cost_usd" => 0
    }

    File.write!(Path.join(root, "plan.json"), Jason.encode!(answer))

    ui = home!(port) |> tell("make everything better") |> says("tell", "I will do this")
    assert says?(ui, "tell", "Pauses the queue")

    # The program got the list of the real actions and the words as data, and no key.
    assert File.read!(Path.join(root, "plan.args")) =~ "queue_pause"

    assert File.read!(Path.join(root, "plan.prompt")) =~
             "<words>\nmake everything better\n</words>"

    refute File.read!(Path.join(root, "plan.env")) =~ "API_KEY"
  end

  test "K102-AC5 without a model, unknown words open More with the search", %{port: port} do
    ui =
      home!(port)
      |> tell("make everything better")
      |> says("tell", "I did not understand. Here is More.")

    ui = await(ui, &(&1.data[{"more", "/more/search"}] == "make everything better"))
    says(ui, "more", "Koba has no action and no page with these words.")
  end
end

defmodule KobaWeb.MadoServerTest do
  @moduledoc "The socket of the interface Mado on a server. See `docs/specs/k102-mado-a2ui.md`."
  use Koba.DataCase, async: false

  setup do
    Koba.ApiFixture.home!()
    start_supervised!(Koba.Jido)
    start_supervised!(Koba.Computers.Connections)
    :ok
  end

  test "K102-AC1 a server gives the socket only to the session of the owner, with the own origin" do
    Koba.ServerFixture.server!()
    host = Koba.ServerFixture.host()

    ask = fn headers ->
      conn = Plug.Test.conn("GET", "/mado/socket") |> Map.put(:host, host)

      conn =
        Enum.reduce(headers, conn, fn {n, v}, conn -> Plug.Conn.put_req_header(conn, n, v) end)

      KobaWeb.Endpoint.call(conn, []).status
    end

    assert ask.([{"origin", Koba.ServerFixture.origin()}]) == 401
    assert ask.([{"origin", "https://example.test"}]) == 403
    assert ask.([]) == 401
  end
end
