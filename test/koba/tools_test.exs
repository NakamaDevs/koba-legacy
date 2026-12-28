defmodule Koba.ToolsTest do
  @moduledoc "The tools of MCP, without their address. See `docs/specs/k33-use-koba-through-mcp.md`."
  use Koba.DataCase, async: false

  import ExUnit.CaptureLog
  import Koba.AgentFixture, except: [ask!: 1, ask!: 2]
  import Koba.ApiFixture

  alias Koba.{Board, Observer, Repo, Work}
  alias Koba.Api.{Act, Answer, Tools}
  alias Koba.Work.{Questions, Run}

  setup do
    start_supervised!(Koba.Jido)
    root = agents!()

    # Rex takes the first tab and says nothing more, so no process of Koba works in the background.
    for name <- ~w(hold silent), do: File.write!(Path.join(root, name), "")
    Work.save_setting(place: "rex", server: nil, folders: %{})
    tracker!([issue(1)])
    start_supervised!(Observer.Once)
    observe!([issue(1), issue(2)])
    on_exit(fn -> File.rm_rf(Path.join(root, "hold")) end)
    :ok
  end

  # As `ash_ai` calls it, after the check of the arguments.
  defp use_tool(name, input \\ %{}) do
    tool = Enum.find(AshAi.exposed_tools(otp_app: :koba), &(&1.name == name))
    {:ok, arguments} = Koba.Api.ToolInput.check(tool, %{"input" => input}, %{})

    with {:ok, %{notice: notice, data: data}, _} <-
           AshAi.Tools.execute(tool, arguments, %{}, encode?: false) do
      assert notice == Tools.notice()
      {:ok, data}
    end
  end

  defp runs, do: Repo.aggregate(Run, :count)

  test "K33-AC4 each tool that reads gives the answer of the API" do
    ask!(run!(1, [mode: "steps", state: "waits"], [{7, "claude", "done", []}]))
    ticket = %{"repository" => "example/repo", "number" => "1"}
    assert use_tool(:status) == {:ok, Answer.status()}
    assert use_tool(:tickets) == {:ok, Answer.tickets()}

    assert use_tool(:tickets, %{"repository" => "example/none"}) ==
             {:ok, Answer.tickets("example/none")}

    assert use_tool(:ticket, ticket) == Answer.ticket("example/repo", "1")
    assert use_tool(:questions) == {:ok, Answer.questions()}
  end

  test "K33-AC5 the tool and the API start the same run" do
    same = &Map.take(&1, [:mode, :place, :server, :step, :prompt, :may_push, :parts])

    for fields <- [
          %{},
          %{"kind" => "fix", "place" => "rex", "step" => 7, "message" => "Be quick"}
        ] do
      assert {:ok, %{started: true} = api} = Act.start("example/repo", "1", fields)
      # Git can fail when two runs make a worktree in one clone at the same time.
      first = settled(api.run.id)
      input = Map.merge(fields, %{"repository" => "example/repo", "number" => 2})
      assert {:ok, %{started: true} = tool} = use_tool(:start, input)
      assert same.(first) == same.(settled(tool.run.id))

      before = runs()
      assert {:ok, %{started: false, run: %{id: id}}} = use_tool(:start, input)
      assert id == tool.run.id
      assert runs() == before
      for answer <- [api, tool], do: :ok = Work.stop(Work.get(answer.run.id))
    end
  end

  test "K33-AC6 after a refused action, only the page can start the ticket" do
    ended = [mode: "steps", state: "stopped", finished_at: ~U[2026-12-26 11:00:00Z]]
    run = run!(1, ended, [{12, "program", "returned", []}])
    ask!(run, %{"reason" => "koba:control"})
    Questions.close(Questions.open(run), "stop", nil)
    ticket = %{"repository" => "example/repo", "number" => "1"}

    for more <- [%{}, %{"message" => "The owner permits mise.toml", "step" => 5}] do
      assert {:error, "only_page: The last run" <> _} = use_tool(:start, Map.merge(ticket, more))
    end

    assert runs() == 1
    {:ok, ticket} = Board.ticket("example/repo", 1)
    assert {:ok, new} = Work.start_steps(ticket, %{})
    settled(new.id)
  end

  test "K33-AC12 an action that Koba does not do has the code of the API" do
    observe!([issue(1)])
    close!(2)
    unknown = %{"repository" => "example/none", "number" => "1"}
    assert {:error, "not_found: Koba does not know this ticket."} = use_tool(:ticket, unknown)
    assert {:error, "not_found: " <> _} = use_tool(:start, unknown)
    closed = %{"repository" => "example/repo", "number" => 2}
    assert {:error, "closed: This ticket is closed."} = use_tool(:start, closed)

    # The text of the error is that of the API, without a path.
    observe!("example/other", [issue(1)])
    ticket = %{"repository" => "example/other", "number" => "1"}
    {:error, "not_started", text} = Act.start("example/other", "1", %{})
    assert use_tool(:start, ticket) == {:error, "not_started: " <> text}
    assert runs() == 0
  end

  test "K33-AC11 an exception of a tool gives a short error, and its text goes nowhere" do
    for fault <- [
          fn -> raise "SECRET-WORDS" end,
          fn -> throw("SECRET-WORDS") end,
          fn -> exit({:"SECRET-WORDS", 1}) end,
          fn -> apply(String, :to_integer, ["SECRET-WORDS"]) end
        ] do
      log =
        capture_log(fn ->
          assert {:error, error} = Tools.answer(fault)
          send(self(), {:text, AshAi.Tool.Errors.format(error)})
        end)

      assert_received {:text, "error: Koba has an error. Its log has the reason."}
      assert log =~ "The API has an error: "
      assert log =~ "tools_test.exs"
      refute log =~ "SECRET"
    end
  end
end
