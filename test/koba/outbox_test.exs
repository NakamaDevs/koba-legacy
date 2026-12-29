defmodule Koba.OutboxTest do
  use Koba.DataCase, async: false

  alias Koba.Outbox

  @sha String.duplicate("a", 40)
  @digest String.duplicate("b", 64)

  setup do
    start_supervised!(Koba.Jido)
    workspace = Ecto.UUID.generate()
    repo = %{"revision" => @sha, "actions" => ~w(git tracker), "protected" => ["main"]}

    policy = %{
      "workspace" => workspace,
      "repositories" => %{"example/app" => repo, "example/web" => repo}
    }

    intent = %{
      "workspace" => workspace,
      "repository" => "example/app",
      "revision" => @sha,
      "ticket" => "1",
      "action" => "git",
      "target" => "feature",
      "digest" => @digest
    }

    %{intent: intent, policy: policy}
  end

  defp restart do
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
  end

  test "K74-AC1 keep a stable intent through restart", %{intent: intent, policy: policy} do
    assert {:ok, entry} = Outbox.enqueue(intent, policy)
    assert entry["state"] == "queued"
    assert {:ok, ^entry} = Outbox.enqueue(intent, policy)
    restart()
    assert {:ok, [^entry]} = Outbox.read(intent["workspace"])
    assert {:error, :invalid_intent} = Outbox.enqueue(Map.put(intent, "command", "write"), policy)

    assert {:error, :invalid_intent} =
             Outbox.enqueue(Map.put(intent, "target", "../other"), policy)
  end

  test "K74-AC2 reject branch protection and changed permissions", %{
    intent: intent,
    policy: policy
  } do
    assert {:error, :protected} = Outbox.enqueue(%{intent | "target" => "main"}, policy)
    assert {:ok, entry} = Outbox.enqueue(intent, policy)

    changed =
      put_in(policy, ["repositories", "example/app", "revision"], String.duplicate("c", 40))

    assert {:ok, [held]} = Outbox.drain(changed, :ok)
    assert held["state"] == "held"
    assert held["reason"] == "stale_revision"
    assert {:error, :not_found} = Outbox.receipt(entry["id"])
    revoked = put_in(policy, ["repositories", "example/app", "actions"], [])
    assert {:ok, [blocked]} = Outbox.drain(revoked, :ok)
    assert blocked["reason"] == "permission"
    assert {:error, :not_found} = Outbox.receipt(entry["id"])
    assert {:ok, [%{"state" => "delivered"}]} = Outbox.drain(policy, :ok)
  end

  test "K74-AC3 reconcile a lost reply once after restart", %{intent: intent, policy: policy} do
    assert {:ok, entry} = Outbox.enqueue(intent, policy)
    assert {:ok, [unknown]} = Outbox.drain(policy, :lost_after)
    assert unknown["state"] == "unknown"
    assert {:ok, receipt} = Outbox.receipt(entry["id"])
    restart()
    assert {:ok, [delivered]} = Outbox.drain(policy, :ok)
    assert delivered["state"] == "delivered"
    assert delivered["attempt"] == 1
    assert delivered["receipt"] == receipt
    assert {:ok, [^delivered]} = Outbox.drain(policy, :ok)
    assert {:ok, ^receipt} = Outbox.receipt(entry["id"])
  end

  test "K74-AC4 an outage never proves absence and a retry is bounded", %{
    intent: intent,
    policy: policy
  } do
    assert {:ok, entry} = Outbox.enqueue(intent, policy)
    assert {:ok, [unknown]} = Outbox.drain(policy, :lost_before)
    assert unknown["state"] == "unknown"
    assert {:ok, [^unknown]} = Outbox.drain(policy, :offline)
    assert {:error, :not_found} = Outbox.receipt(entry["id"])
    assert {:ok, [second]} = Outbox.drain(policy, :lost_before)
    assert second["attempt"] == 2
    assert {:ok, [held]} = Outbox.drain(policy, :ok)
    assert held["state"] == "held"
    assert held["reason"] == "retry_limit"
    assert {:ok, [^held]} = Outbox.drain(policy, :ok)
    assert {:error, :not_found} = Outbox.receipt(entry["id"])
  end

  test "K74-AC3 a policy hold still reconciles a late Git receipt", %{
    intent: intent,
    policy: policy
  } do
    alias Koba.Outbox.GitFixture

    assert {:ok, entry} = Outbox.enqueue(intent, policy)
    root = GitFixture.create(entry["id"])
    on_exit(fn -> File.rm_rf!(root) end)

    assert {:ok, unknown} = Outbox.reconcile(policy, entry["id"], :lost_before, GitFixture)
    assert unknown["state"] == "unknown"
    revoked = put_in(policy, ["repositories", "example/app", "actions"], [])
    assert {:ok, held} = Outbox.reconcile(revoked, entry["id"], :ok, GitFixture)
    assert held["state"] == "held"
    assert held["reason"] == "permission"

    assert {:ok, receipt} = GitFixture.deliver(unknown, :ok)
    restart()
    assert {:ok, delivered} = Outbox.reconcile(policy, entry["id"], :ok, GitFixture)
    assert delivered["state"] == "delivered"
    assert delivered["attempt"] == 1
    assert delivered["receipt"] == receipt
    assert {:ok, ^receipt} = GitFixture.lookup(entry["id"], :ok)
    reflog = Koba.GitFixture.git!(root, ["reflog", "show", "refs/koba/" <> entry["id"]])
    assert length(String.split(reflog, "\n")) == 1
  end

  test "K74-AC5 a conflict does not block another repository", %{intent: intent, policy: policy} do
    assert {:ok, first} = Outbox.enqueue(intent, policy)

    assert {:error, :conflict} =
             Outbox.enqueue(%{intent | "digest" => String.duplicate("d", 64)}, policy)

    assert {:ok, _} = Outbox.drain(policy, :conflict)
    other = %{intent | "repository" => "example/web", "action" => "tracker", "target" => "status"}
    assert {:ok, _} = Outbox.enqueue(other, policy)
    assert {:ok, [conflict, delivered]} = Outbox.drain(policy, :ok)
    assert conflict["id"] == first["id"]
    assert conflict["state"] == "conflict"
    assert delivered["state"] == "delivered"
    assert delivered["attempt"] == 1
  end

  test "K74-AC6 concurrent drains keep one claim and isolate a workspace", %{
    intent: intent,
    policy: policy
  } do
    assert {:ok, first} = Outbox.enqueue(intent, policy)
    results = 1..2 |> Task.async_stream(fn _ -> Outbox.drain(policy, :ok) end) |> Enum.to_list()
    assert Enum.all?(results, &match?({:ok, {:ok, [_]}}, &1))
    assert {:ok, [%{"state" => "delivered", "attempt" => 1}]} = Outbox.read(policy["workspace"])
    workspace = Ecto.UUID.generate()
    assert {:error, :workspace} = Outbox.enqueue(%{intent | "workspace" => workspace}, policy)

    assert {:ok, second} =
             Outbox.enqueue(%{intent | "workspace" => workspace}, %{
               policy
               | "workspace" => workspace
             })

    refute first["id"] == second["id"]
    assert {:error, :not_found} = Outbox.receipt(second["id"])
  end
end
