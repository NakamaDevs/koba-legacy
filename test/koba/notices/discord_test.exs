defmodule Koba.Notices.DiscordTest do
  @moduledoc """
  The messages to a false Oshaberi. No test sends a real message. See
  `docs/specs/k49-notifications-and-discord.md`.
  """
  use Koba.DataCase, async: false

  import Koba.ApiFixture, only: [run!: 3, ask!: 2]

  alias Koba.{Notices, Repo, Workspace}
  alias Koba.Notices.{Discord, Message, Notice}
  alias Koba.Work.Questions

  @config %{
    "schema_version" => 1,
    "discord" => %{
      "url" => "https://oshaberi.example.com",
      "guild" => "12345",
      "threads" => %{"Repo" => "67890"},
      "page" => "https://koba.example.test"
    },
    "repositories" => [%{"repository" => "example/repo"}]
  }

  setup do
    start_supervised!({Task.Supervisor, name: Koba.Work.Programs})
    config!(@config)
    github!(false)
    :ok
  end

  defp config!(config) do
    {:ok, config} = Koba.Config.normalize(config)
    path = Path.join(System.tmp_dir!(), "koba-#{System.unique_integer([:positive])}.json")
    File.write!(path, Koba.Config.encode(config))
    :ok = Workspace.read_config(path)
    File.rm!(path)
  end

  # What the last read of GitHub says about the repository.
  defp github!(private) do
    counts = %{"repository" => "Example/repo", "issues" => 1, "pulls" => 0, "commits" => 0}
    counts = if private == nil, do: counts, else: Map.put(counts, "private", private)
    scan = fn -> %{repositories: [], tickets: %{}} end
    :ok = Workspace.observe(scan, fn -> {:ok, [counts]} end)
  end

  defp stopped!(number \\ 7, question \\ "Which color?") do
    run = run!(number, [mode: "steps", state: "waits"], [{7, "claude", "done", []}])
    ask!(run, %{"question" => question})
    :ok = Koba.Work.Notice.stopped(run, :question)
    run
  end

  defp answer!(run) do
    Questions.close(Questions.open(run), "answer", "Blue")
    Notices.settle()
  end

  defp later(minutes), do: DateTime.add(DateTime.utc_now(:second), minutes, :minute)

  # The false Oshaberi. `status` is what it says about each message.
  defp oshaberi(status \\ "delivered", post \\ 202) do
    test = self()

    plug = fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/v1/destinations"} ->
          list = for id <- ~w(67890 99999), do: %{name: "thread:" <> id, thread_id: id}
          Req.Test.json(conn, %{destinations: list})

        {"POST", "/v1/messages"} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test, {:sent, Jason.decode!(body)})
          conn |> Plug.Conn.put_status(post) |> Req.Test.json(%{id: "m1"})

        {"GET", "/v1/messages/m1"} ->
          Req.Test.json(conn, %{id: "m1", status: status, error_code: "rejected"})
      end
    end

    [token: "synthetic", wait: 0, req: [plug: plug]]
  end

  defp work(minutes, options \\ oshaberi()), do: Discord.work(later(minutes), options)
  defp message, do: Repo.one!(from(m in Message, order_by: [desc: m.id], limit: 1))

  test "K49-AC7 nothing goes out before the owner turns the repository on" do
    assert [%{repository: "example/repo", on?: false, place: {:thread, "Repo"}}] =
             Discord.projects()

    stopped!()
    work(5)
    refute_received {:sent, _}

    # What occurred before it does not go.
    Discord.turn("example/repo", true)
    work(5)
    refute_received {:sent, _}
    assert [%{on?: true}] = Discord.projects()

    # And after the owner turned it off, what waits does not go.
    stopped!(8)
    Discord.turn("example/repo", false)
    work(5)
    refute_received {:sent, _}
    assert Repo.all(Message) == []
  end

  test "K49-AC8 one message with its delivery, also after a new start" do
    Discord.turn("Example/Repo", true)
    run = stopped!()
    work(0)
    refute_received {:sent, _}

    # Koba ends in the middle of the delivery, so nothing says if the message arrived.
    crash = fn _ -> raise "the end of Koba" end
    options = [token: "synthetic", wait: 0, req: [adapter: crash]]
    assert_raise RuntimeError, fn -> work(1, options) end

    :ok = Koba.Work.Notice.stopped(Repo.reload(run), :question)
    key = message().key
    work(2)
    assert_received {:sent, %{"destination" => "thread:67890", "idempotency_key" => ^key} = sent}

    [notice] = Repo.all(Notice)

    assert sent["content"] ==
             "**example/repo #7: Synthetic 7**\nStep 7 needs your answer: Which color?\n" <>
               "Ticket: <https://koba.example.test/notifications/#{notice.id}>"

    work(3)
    refute_received {:sent, _}
    assert %{state: "delivered", delivered_at: %DateTime{}} = message()
  end

  test "K49-AC9 two stops in one minute are one message" do
    Discord.turn("example/repo", true)
    stopped!(7)
    stopped!(8)
    work(1)
    assert_received {:sent, %{"content" => content}}
    assert content =~ "#7"
    assert content =~ "#8"
    refute_received {:sent, _}
  end

  test "K49-AC9 more than one message can hold goes to the next one" do
    Discord.turn("example/repo", true)
    for number <- 1..30, do: stopped!(number, String.duplicate("a", 100) <> "?")
    work(1)
    texts = for _ <- 1..3, do: assert_receive({:sent, _}) |> elem(1) |> Map.get("content")
    assert Enum.all?(texts, &(String.length(&1) <= 2000))
    assert Repo.aggregate(from(n in Notice, where: is_nil(n.message_id)), :count) == 0
  end

  test "K49-AC10 the answer gives a second message, and an early one gives none" do
    Discord.turn("example/repo", true)
    run = stopped!(7)
    work(1)
    assert_received {:sent, _}
    answer!(run)
    work(1)
    assert_received {:sent, %{"content" => "**example/repo #7** does not need your answer now."}}
    work(9)
    refute_received {:sent, _}

    answer!(stopped!(8))
    work(9)
    refute_received {:sent, _}
  end

  test "K49-AC10 a failed run that goes on" do
    Discord.turn("example/repo", true)
    run = run!(7, [mode: "steps", state: "failed"], [])
    :ok = Koba.Work.Notice.stopped(run, :failed)
    work(1)
    assert_received {:sent, %{"content" => content}}
    assert content =~ "Step 7 stopped with an error.\n"
    Koba.Work.update(run, state: "working")
    Notices.settle()
    work(1)
    assert_received {:sent, %{"content" => "**example/repo #7** goes on."}}
  end

  test "K49-AC11 a private ticket gives only its number and the kind" do
    Discord.turn("example/repo", true)

    for {private, number} <- [{true, 7}, {nil, 8}] do
      github!(private)
      run = stopped!(number, "Secret question?")
      work(1)
      assert_received {:sent, %{"content" => content}}

      assert content =~
               ~r{\A\*\*##{number}\*\* needs your answer\.\nTicket: <https://koba.example.test/notifications/\d+>\z}

      answer!(run)
      work(1)
      assert_received {:sent, %{"content" => content}}
      assert content == "**##{number}** does not need your answer now."
    end

    # The repository is public, but Linear is not.
    github!(false)
    stopped!("ABC-9", "Secret question?")
    work(1)
    assert_received {:sent, %{"content" => "**ABC-9** needs your answer.\nTicket: " <> _}}
  end

  test "K49-AC14 K49-AC15 a run on Rex has two links, and without an address there is none" do
    Discord.turn("example/repo", true)
    run = run!(7, [mode: "steps", state: "failed", place: "rex", session: "session:1"], [])
    :ok = Koba.Work.Notice.stopped(run, :failed)
    [notice] = Repo.all(Notice)
    work(1)
    assert_received {:sent, %{"content" => content}}
    assert content =~ "\nRex: <https://koba.example.test/notifications/#{notice.id}/rex>"

    {_, config} = pop_in(@config["discord"]["page"])
    config!(config)
    stopped!(8)
    work(1)
    assert_received {:sent, %{"content" => content}}
    refute content =~ "https://"
  end

  test "K49-AC11 a text has no path of the computer, no mention, and no format" do
    Discord.turn("example/repo", true)
    stopped!(7, "@everyone read /Users/owner/a.txt or <@123> **now** [a](b)?")
    work(1)
    assert_received {:sent, %{"content" => content}}
    refute content =~ "/Users"
    refute content =~ "@everyone"
    # A mention needs its sign directly before the name or the number.
    refute content =~ ~r/@[\w&!]/
    assert content =~ "\\*\\*now\\*\\*"
  end

  test "K49-AC12 a failed delivery has its reason, and the owner can try again" do
    Discord.turn("example/repo", true)
    stopped!()
    off = oshaberi("failed")

    for minutes <- [1, 2, 4, 8, 16] do
      work(minutes, off)
      assert_received {:sent, _}
      # Not before its time.
      work(minutes, off)
      refute_received {:sent, _}
    end

    assert %{state: "failed", error: "Discord did not accept" <> _} = message()
    work(60, off)
    refute_received {:sent, _}

    Discord.again(message().id)
    work(1)
    assert_received {:sent, _}
    assert message().state == "delivered"
  end

  test "K49-AC12 a message that perhaps arrived keeps its key" do
    Discord.turn("example/repo", true)
    run = stopped!()
    work(1, oshaberi("delivered", 503))
    assert_received {:sent, %{"idempotency_key" => key}}
    # Its answer does not stop it, because the first message can be in the thread.
    answer!(run)
    work(5)
    assert_received {:sent, %{"idempotency_key" => ^key}}
    assert_received {:sent, %{"content" => "**example/repo #7** does not need" <> _}}
  end

  test "K49-AC12 no token and no thread" do
    Discord.turn("example/repo", true)
    config!(put_in(@config["discord"]["threads"], %{}))
    assert [%{place: nil}] = Discord.projects()
    stopped!()
    work(1)
    refute_received {:sent, _}
    assert %{state: "failed", error: "koba.json has no thread" <> _} = message()

    # The feed takes what has no thread.
    config!(update_in(@config["discord"], &Map.merge(&1, %{"threads" => %{}, "feed" => "99999"})))
    assert [%{place: :feed}] = Discord.projects()
    Discord.again(message().id)
    work(1)
    assert_received {:sent, %{"destination" => "thread:99999"}}
  end

  test "koba.json: the feed and the page are optional, and Koba checks them" do
    assert {:error, "discord.page" <> _} =
             Koba.Config.normalize(put_in(@config["discord"]["page"], "http://a.b"))

    assert {:error, "discord:" <> _} =
             Koba.Config.normalize(put_in(@config["discord"]["feed"], "x"))
  end
end
