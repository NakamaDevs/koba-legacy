defmodule Koba.WorkHistoryTest do
  use Koba.DataCase, async: false

  import Koba.ApiFixture
  alias Koba.Work.{Attempts, Handoff, History}
  alias Jido.{Session, Thread}

  @sha String.duplicate("a", 40)
  @merged String.duplicate("b", 40)

  test "K62-AC1 K62-AC3 a Jido thread keeps the order and identity of stored attempts" do
    run =
      run!(
        1,
        [mode: "steps", engine: "flow", state: "stopped", finished_at: DateTime.utc_now(:second)],
        [
          {9, "program", "failed", [old: true, turn: 2, proof: %{"output" => "private log"}]},
          {9, "fix", "done",
           [turn: 3, prompt: "private prompt", handoff: %{"summary" => "private summary"}]},
          {9, "program", "done", [turn: 4, events: [%{"text" => "private event"}]]}
        ]
      )

    attempts = Attempts.list(run)
    assert %Session{id: id, status: :closed} = session = History.session(run, attempts)
    assert id == run.id
    json = session |> Session.encode() |> Jason.encode!()
    refute json =~ "private"
    assert {:ok, restored} = json |> Jason.decode!() |> Session.decode()
    entries = Thread.to_list(restored.thread)
    assert Enum.map(entries, & &1.id) == Enum.map(attempts, & &1.id)
    assert Enum.map(entries, & &1.payload["turn"]) == [2, 3, 4]
    assert hd(entries).payload["old"]
    assert entries == History.session(run, Attempts.list(run)).thread.entries
    legacy = History.session(%{run | engine: "runner"}, attempts)
    assert Thread.last(legacy.thread).payload["turn"] == nil
  end

  test "K82-AC10 both attempts of one verification are visible without log output" do
    checks =
      for {status, n} <- [{75, 1}, {0, 2}] do
        %{
          "name" => "verify:assets",
          "attempt" => n,
          "status" => status,
          "output" => "private output"
        }
      end

    proof = %{
      "programs" => [%{"program" => "mise run verify", "status" => 0, "checks" => checks}]
    }

    run = run!(1, [mode: "steps"], [{9, "program", "done", [proof: proof]}])
    [result] = History.read([run])

    assert [
             %{label: "mise run verify", status: "passed"},
             %{label: "verify:assets · Try 1", status: "failed"},
             %{label: "verify:assets · Try 2", status: "passed"}
           ] = result.items

    refute Jason.encode!(result) =~ "private output"
  end

  test "K64-AC1 K64-AC2 an exit, a delivery check and a later merge have separate meanings" do
    proof = %{
      "commit" => @sha,
      "status" => 0,
      "conditions" => [
        %{"name" => "checks", "ok" => false},
        %{"name" => "review", "ok" => true}
      ],
      "programs" => [%{"program" => "mise run verify", "status" => 3}]
    }

    run =
      run!(1, [mode: "steps"], [
        {12, "program", "returned", [proof: proof, old: true]},
        {12, "program", "done",
         [handoff: %{"summary" => "Merged", "commit" => @merged, "pull_request" => "42"}]}
      ])

    [merged, returned] = History.read([run])
    assert returned.state == "returned"
    assert returned.old

    assert Enum.any?(
             returned.items,
             &(&1.kind == "check" and &1.status == "failed" and &1.label == "checks")
           )

    assert Enum.any?(
             returned.items,
             &(&1.kind == "command" and &1.status == "failed" and &1.label == "mise run verify")
           )

    assert Enum.any?(
             returned.items,
             &(&1.href == "https://github.com/example/repo/commit/#{@sha}")
           )

    assert Enum.any?(
             merged.items,
             &(&1.href == "https://github.com/example/repo/commit/#{@merged}")
           )

    assert Enum.any?(merged.items, &(&1.href == "https://github.com/example/repo/pull/42"))
  end

  test "K64-AC2 keep useful artifacts, distinguish claims and refuse unsafe references" do
    kinds = ~w(screenshot demo document diagram report monitoring link)
    files = for k <- kinds, do: %{"kind" => k, "label" => k, "ref" => "https://example.test/#{k}"}

    data = %{
      "summary" => "Retried the import",
      "result" => "done",
      "artifacts" => files,
      "files" => ["docs/guide.md"],
      "evidence" => [%{"test" => "test/a_test.exs", "criterion" => "K1-AC1"}]
    }

    assert {:ok, %{"artifacts" => ^files} = saved} = Handoff.check(data, 7)
    run = run!(1, [mode: "steps"], [{7, "claude", "done", [handoff: saved]}])
    [row] = History.read([run])

    assert Enum.all?(kinds, fn k ->
             Enum.any?(row.items, &(&1.kind == k && &1.href == "https://example.test/#{k}"))
           end)

    assert Enum.any?(row.items, &(&1.kind == "test" and &1.status == "reported"))
    assert Enum.any?(row.items, &(&1.label == "docs/guide.md" and &1.href == nil))

    for unsafe <- [
          "http://example.test",
          "javascript:alert(1)",
          "//example.test",
          "../x",
          "file:///tmp/x",
          "https://a@example.test/x",
          "https://site.test/video?key=secret",
          "docs/%2e%2e/x"
        ] do
      assert {:error, _} =
               Handoff.check(%{data | "artifacts" => [%{hd(files) | "ref" => unsafe}]}, 7)
    end
  end
end
