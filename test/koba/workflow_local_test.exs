defmodule Koba.WorkflowLocalTest do
  use Koba.DataCase, async: false

  alias Koba.Workflow
  alias Koba.Workflow.Local

  test "K65-AC10 the local profile checks the selected Git tree, format and criteria once" do
    start_supervised!(Koba.Jido)
    assert {:ok, first} = Workflow.check(:koba)
    assert first["status"] == "passed"
    assert {:ok, history} = Workflow.history(first["id"])
    assert {:ok, ^first} = Workflow.check(:koba)
    assert {:ok, ^history} = Workflow.history(first["id"])
    assert Enum.map(first["steps"], & &1["id"]) == ~w(diff format criteria join)
    assert Enum.all?(first["steps"], &(&1["evidence"]["environment"] == "local"))
    assert Enum.all?(first["steps"], &(&1["evidence"]["source"] =~ ~r/\A[0-9a-f]{40,64}\z/))
    assert Enum.any?(history, &(&1["kind"] == "plan"))
    assert Enum.any?(history, &(&1["steps"] == ["join"]))
    refute Jason.encode!(history) =~ File.cwd!()
    refute Jason.encode!(history) =~ "defmodule"
  end

  test "K65-AC11 only the checks that use a changed file get a new key" do
    assert {:ok, captured} = Local.capture()
    first = Local.plan(captured)
    changed = put_in(captured, [:files, "docs/specs/k65-local-workflows.md"], "A different spec.")
    second = Local.plan(changed)
    keys = fn plan -> Map.new(plan["steps"], &{&1["id"], &1["input"]}) end
    assert keys.(first)["diff"] == keys.(second)["diff"]
    assert keys.(first)["format"] == keys.(second)["format"]
    refute keys.(first)["criteria"] == keys.(second)["criteria"]
    assert {:error, :changed_input} = Local.verify(second)
    assert {:error, :missing_input} = Local.plan(%{captured | files: %{}})
  end

  test "K65-AC11 bad format and missing tests give distinct failures" do
    assert {:error, :format} = Local.format("x=1\n")
    assert :ok = Local.format("x = 1\n")
    assert {:error, :format} = Local.format("x = [\n")
    assert {:error, :criteria} = Local.criteria("Scenario: K65-AC11", "test \"K65-AC1 a check\"")
  end

  test "K65-AC12 a synthetic plan cannot request a local command or supply a path" do
    assert {:error, :unknown_profile} = Workflow.check("other")
    assert {:ok, captured} = Local.capture()
    plan = Local.plan(captured)
    start_supervised!(Koba.Jido)
    before = Workflow.read(plan["id"])
    assert {:error, :invalid_plan} = Workflow.start(plan)
    assert {:error, :invalid_plan} = Workflow.start(Map.put(Workflow.demo(), "path", "somewhere"))

    assert {:error, :invalid_plan} =
             Workflow.start(Map.put(Workflow.demo(), "command", "unknown"))

    assert Workflow.read(plan["id"]) == before
  end
end
