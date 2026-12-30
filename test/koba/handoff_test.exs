defmodule Koba.HandoffTest do
  use ExUnit.Case, async: true

  import Koba.GitFixture, only: [git!: 2]

  alias Koba.Work.{Handoff, Schema}

  @base %{"result" => "done", "summary" => "The export works."}
  @examples "test/support/handoffs.json" |> File.read!() |> Jason.decode!()
  @external_resource "test/support/handoffs.json"

  setup do
    folder = Path.join(System.tmp_dir!(), "koba-handoff-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    File.cp!("priv/work/event.pl", Path.join(folder, "event.pl"))
    on_exit(fn -> File.rm_rf(folder) end)
    %{folder: folder}
  end

  defp data(example) do
    question = example["question"]

    questions =
      if question, do: [Map.merge(Koba.AgentFixture.question(), question)], else: []

    @base |> Map.put("questions", questions) |> Map.merge(example["change"])
  end

  # The hook that Claude Code calls before it takes the structured output.
  defp hook(folder, data, step) do
    File.write!(Path.join(folder, "step-number"), "#{step}\n")
    File.write!(Path.join(folder, "refused"), "")
    input = %{hook_event_name: "PreToolUse", tool_name: "StructuredOutput", tool_input: data}
    File.write!(Path.join(folder, "hook.json"), Jason.encode!(input))

    {output, 0} =
      Koba.Command.run(["perl", Path.join(folder, "event.pl")],
        input: Path.join(folder, "hook.json")
      )

    if output == "" do
      []
    else
      %{"permissionDecision" => "deny", "permissionDecisionReason" => reason} =
        Jason.decode!(output)["hookSpecificOutput"]

      assert reason =~ "Correct it, and give it again."
      reason |> String.split("\n") |> Enum.drop(-1)
    end
  end

  test "K23-AC14 K23-AC16 K23-AC50 both programs find the same errors", %{folder: folder} do
    for %{"name" => name, "step" => step, "errors" => errors} = example <- @examples do
      data = data(example)
      assert {name, hook(folder, data, step)} == {name, errors}

      case Handoff.check(data, step) do
        {:ok, _} -> assert {name, errors} == {name, []}
        {:error, found} -> assert {name, found} == {name, errors}
      end
    end
  end

  test "K23-AC50 the limit is 6,000 bytes", %{folder: folder} do
    text = &%{"text" => String.duplicate("é", &1)}
    evidence = List.duplicate(text.(140), 19)
    base = Map.put(@base, "evidence", evidence)
    left = 6_000 - byte_size(Jason.encode!(base))
    good = Map.put(base, "order", String.duplicate("a", left - 11))
    assert byte_size(Jason.encode!(good)) == 6_000
    assert {:ok, _} = Handoff.check(good, 7)
    assert hook(folder, good, 7) == []

    long = Map.update!(good, "order", &(&1 <> "a"))
    assert Handoff.check(long, 7) == {:error, ["the handoff has more than 6,000 bytes"]}
    assert hook(folder, long, 7) == ["the handoff has more than 6,000 bytes"]
  end

  describe "K23-AC52 the schema" do
    @known ~w(result summary decisions files evidence criteria findings data questions artifacts facts
             growth acceptance)

    test "permits only what Koba knows, and asks for what the later steps need" do
      for step <- 1..20 do
        schema = Schema.of(step)
        names = Map.keys(schema["properties"])
        assert names -- @known == []
        assert schema["required"] -- names == []
        assert "criteria" in names == step in [2, 3]
        assert "findings" in names == (step == 10)
        assert "changes_needed" in schema["properties"]["result"]["enum"] == (step == 10)
      end

      assert Schema.of(2)["required"] == ~w(result summary criteria)
      assert Schema.of(3)["required"] == ~w(result summary criteria files)
      assert Schema.of(9, "fix")["required"] == ~w(result summary files)
    end

    test "has the limits of the check" do
      # Each text with the longest size that the schema permits, and each list with its most parts.
      for step <- [2, 3, 7, 10], {path, schema} <- parts(Schema.of(step), []) do
        max = schema["maxLength"] || schema["maxItems"]
        errors = check(step, put(path, value(schema, max + 1)))
        assert Enum.any?(errors, &(&1 =~ "#{max}")), "#{inspect(path)}: #{inspect(errors)}"
      end
    end

    # The texts and the lists of a schema, with their places.
    defp parts(%{"properties" => properties}, path),
      do: Enum.flat_map(properties, fn {name, schema} -> parts(schema, path ++ [name]) end)

    defp parts(%{"items" => items} = schema, path),
      do: [{path, schema} | parts(items, path ++ [0])]

    defp parts(%{"maxLength" => _} = schema, path), do: [{path, schema}]
    defp parts(_, _path), do: []

    defp value(%{"type" => "string"}, size), do: String.duplicate("a", size)
    defp value(_, size), do: List.duplicate("a", size)

    defp put([], value), do: value
    defp put([0 | path], value), do: List.duplicate(put(path, value), 2)
    defp put([name | path], value), do: %{name => put(path, value)}

    defp check(step, data) do
      {:error, errors} = Handoff.check(data, step)
      errors
    end
  end

  test "K28-AC14 a question that names a commit of the branch needs the field", %{folder: folder} do
    work = Path.join(folder, "work")
    File.mkdir_p!(work)
    File.write!(Path.join(folder, "worktree"), work <> "\n")
    git!(work, ~w(init -q -b main))

    commit = fn text ->
      identity = ~w(-c user.name=Synthetic -c user.email=synthetic@example.test)
      git!(work, identity ++ ~w(-c commit.gpgsign=false commit -q --allow-empty -m) ++ [text])
      git!(work, ~w(rev-parse HEAD))
    end

    old = commit.("on main")
    git!(work, ~w(update-ref refs/remotes/origin/main HEAD))
    gone = commit.("gone")
    git!(work, ~w(reset -q --hard HEAD^))
    mine = commit.("mine")

    ask = fn sentence, more ->
      question = Map.merge(%{"reason" => "product_choice", "needed_step" => 12}, more)
      question = Map.put(question, "question", sentence)
      hook(folder, data(%{"question" => question, "change" => %{}}), 11)
    end

    short = String.slice(mine, 0, 7)
    missing = "questions[0].commit is missing. The question names the commit #{mine}"
    assert ask.("May the message of #{short} change?", %{}) == [missing]
    assert ask.("May the message of #{String.upcase(mine)} change?", %{}) == [missing]
    assert ask.("May the message of #{short} change?", %{"commit" => mine}) == []

    # Other words and older commits need nothing.
    for text <- ["defaced", "1234567", String.slice(old, 0, 9)],
        do: assert(ask.("Is #{text} good?", %{}) == [])

    for commit <- [gone, String.duplicate("b", 40)],
        do:
          assert(
            ask.("Is it good?", %{"commit" => commit}) ==
              ["questions[0].commit is not on the branch"]
          )

    {:ok, handoff} =
      Handoff.check(
        data(%{
          "question" => %{"reason" => "product_choice", "needed_step" => 12, "commit" => mine},
          "change" => %{}
        }),
        11
      )

    assert [%{"commit" => ^mine}] = handoff["questions"]
  end

  test "Koba keeps only the parts that it knows" do
    {:ok, handoff} = Handoff.check(Map.put(@base, "order", "Push now"), 7)
    refute Map.has_key?(handoff, "order")
    assert handoff["files"] == []
  end

  # The table of the spec, with the sources of each step.
  @table %{
    1 => [],
    2 => [1],
    3 => [1, 2],
    5 => [2, 3, 4],
    6 => [],
    7 => [2, 3, 4, 5, 6],
    8 => [3, 5, 7, 11],
    9 => [8],
    10 => [3, 4, 5, 7, 8, 9, 10, 11],
    11 => [3, 4, 5, 9, 10],
    12 => [3, 5, 7, 8, 9, 10, 11],
    13 => [12],
    14 => [13],
    # The session that accepts the work (#81) also gets the evidence of the checks, the correction, and the server.
    15 => [3, 7, 9, 11, 13, 14],
    16 => [3, 5, 7, 8, 9, 10, 11, 14, 15],
    17 => [14, 16],
    18 => [16, 17],
    19 => [3, 16, 17, 18],
    20 => Enum.to_list(1..19)
  }

  test "K23-AC3 each step gets only its sources" do
    {:ok, full} =
      Handoff.check(data(Enum.find(@examples, &(&1["name"] == "all parts"))), 7)

    full = Map.merge(full, %{"commit" => "abc", "version" => "1.0.0", "pull_request" => "2"})
    all = Map.new(1..20, &{&1, full})

    for {step, sources} <- @table do
      parts = Handoff.for_step(step, all)
      assert {step, Enum.map(parts, &elem(&1, 0))} == {step, sources}

      # The reasons and the other options do not go on.
      for {_, %{"decisions" => decisions}} <- parts,
          decision <- decisions,
          do: assert(Map.keys(decision) == ["evidence", "text"])
    end

    assert Handoff.for_step(9, all) == [{8, %{"commit" => "abc"}}]
    # The review does not get the explanation of the code.
    assert Handoff.for_step(10, all) |> List.keyfind(7, 0) |> elem(1) |> Map.keys() == [
             "evidence"
           ]
  end

  test "a source without a handoff is missing, but not one that is only for a return" do
    assert Handoff.for_step(9, %{}) == [{8, :missing}]
    assert Enum.map(Handoff.for_step(8, %{}), &elem(&1, 0)) == [3, 5, 7]
    refute List.keymember?(Handoff.for_step(10, %{}), 11, 0)
  end

  test "step 4 gets the questions of all steps until then" do
    question =
      Map.merge(Koba.AgentFixture.question(), %{"reason" => "product_choice", "needed_step" => 7})

    {:ok, with_question} = Handoff.check(Map.put(@base, "questions", [question]), 3)
    {:ok, without} = Handoff.check(@base, 2)

    assert [{3, %{"questions" => [%{"needed_step" => 7}]}}] =
             Handoff.for_step(4, %{2 => without, 3 => with_question})
  end
end
