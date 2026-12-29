defmodule Koba.Upkeep.DraftTest do
  use Koba.DataCase, async: false

  import Koba.{AgentFixture, BoardFixture}

  alias Koba.{Tasks, Upkeep}
  alias Koba.Upkeep.Rules

  @files %{
    "README.md" => "Read me",
    "docs/project-board.md" => "Each item has a milestone",
    "docs/other.md" => "No"
  }

  setup do
    root = agents!()
    Koba.Work.save_setting(place: "headless")
    server!()

    draft = %{
      milestones: [%{name: "Server v1", labels: ["component:server"], about: "The server"}],
      status: %{missing: "Todo"},
      stale: nil,
      text_from: ["a-stranger"]
    }

    answer = %{is_error: false, structured_output: draft, total_cost_usd: 0.1}
    File.write!(Path.join(root, "plan.json"), Jason.encode!(answer))
    %{root: root}
  end

  test "K44-AC15 without a file, the owner gets a draft, and then a preview with it", %{
    root: root
  } do
    github = github!([issue(1, labels: ["component:server"])], github: [files: @files])
    assert preview!() == nil
    {[run], 1} = Tasks.history("board:example/repo", 5)

    assert {run.state, run.steps["preview"]["text"]} ==
             {"done", "The draft of the rules waits for you"}

    own = Upkeep.own_rules("example/repo")
    assert own.accepted_at == nil
    assert {:ok, rules} = Rules.parse(own.draft, %{})
    assert %{"board" => 5, "status" => %{"missing" => "Todo"}, "text_from" => []} = rules
    # Only the owner decides whose texts the model reads.
    assert own.draft =~ ~s("text_from": [])
    prompt = File.read!(Path.join(root, "plan.prompt"))
    assert prompt =~ "Each item has a milestone" and prompt =~ "Read me"
    refute prompt =~ "Text of 1"

    # The next start keeps the draft. The model is not asked again.
    File.rm!(Path.join(root, "plan.prompt"))
    assert preview!() == nil
    refute File.exists?(Path.join(root, "plan.prompt"))

    assert {:error, error} =
             Upkeep.accept_rules(
               "example/repo",
               ~s({"schema_version": 1, "x": 1}),
               "this computer"
             )

    assert error =~ "x"
    assert {:error, error} = Upkeep.accept_rules("example/repo", done(), "this computer")
    assert error =~ "Done"

    # The owner changes the draft, and accepts it.
    text = Rules.encode(rules(%{"text_from" => []}))
    assert :ok = Upkeep.accept_rules("example/repo", text, "this computer")

    assert %{draft: ^text, accepted_from: "this computer", accepted_at: %DateTime{}} =
             Upkeep.own_rules("example/repo")

    assert %{state: "open", rows: [%{after: ["Server v1"]}]} = preview!()
    assert changes(github) == []

    # When the file exists, only the file counts.
    set(github, files: %{".koba/board.json" => ~s({"schema_version": 1})})
    assert preview!().state == "empty"
  end

  defp done, do: Jason.encode!(rules(%{"status" => %{"missing" => "Done"}}))

  test "K44-AC15 an answer of the model that is not usable gives an error", %{root: root} do
    github!([issue(1)], github: [files: @files])
    File.write!(Path.join(root, "plan.json"), "nothing")
    assert preview!() == nil
    assert {[%{state: "failed", error: "" <> _}], 1} = Tasks.history("board:example/repo", 5)
    assert Upkeep.own_rules("example/repo") == nil
  end
end
