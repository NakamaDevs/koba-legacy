defmodule Koba.OutboxReplayTest do
  @moduledoc "A lost reply and a restart. See `docs/specs/k74-local-outbox.md`."
  use Koba.DataCase, async: false

  alias Koba.{LocalJournal, Outbox}
  alias Koba.Outbox.Fixture

  @sha String.duplicate("a", 40)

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
      "digest" => String.duplicate("b", 64)
    }

    {:ok, entry} = Outbox.enqueue(intent, policy)
    %{entry: entry, intent: intent, policy: policy}
  end

  defp restart do
    :ok = stop_supervised(Koba.Jido)
    start_supervised!(Koba.Jido)
  end

  defp changed(policy, field, value),
    do: put_in(policy, ["repositories", "example/app", field], value)

  test "K74-AC3 a late receipt also resolves an operation at the limit", %{
    entry: entry,
    policy: policy
  } do
    for _ <- 1..2, do: {:ok, _} = Outbox.drain(policy, :lost_before)
    assert {:ok, [held]} = Outbox.drain(policy, :ok)
    assert %{"state" => "held", "reason" => "retry_limit", "attempt" => 2} = held

    # The destination stored the second attempt after the check.
    assert {:ok, receipt} = Fixture.deliver(held, :ok)
    restart()
    assert {:ok, [^held]} = Outbox.drain(policy, :offline)
    assert {:ok, [delivered]} = Outbox.drain(policy, :ok)
    assert %{"state" => "delivered", "attempt" => 2, "receipt" => ^receipt} = delivered
    assert {:ok, ^receipt} = Outbox.receipt(entry["id"])
  end

  test "K74-AC2 a replay checks the revision and the permission again", %{
    entry: entry,
    policy: policy
  } do
    assert {:ok, [%{"state" => "unknown"}]} = Outbox.drain(policy, :lost_before)
    restart()

    for {field, value, reason} <- [
          {"revision", String.duplicate("c", 40), "stale_revision"},
          {"actions", ["tracker"], "permission"},
          {"protected", ["feature"], "protected"}
        ] do
      assert {:ok, [held]} = Outbox.drain(changed(policy, field, value), :ok)
      assert %{"state" => "held", "reason" => ^reason, "attempt" => 1} = held
      assert {:error, :not_found} = Outbox.receipt(entry["id"])
    end
  end

  test "K74-AC3 a revoked permission does not hide an effect that is there", %{
    entry: entry,
    policy: policy
  } do
    assert {:ok, [%{"state" => "unknown"}]} = Outbox.drain(policy, :lost_after)
    restart()
    assert {:ok, [delivered]} = Outbox.drain(changed(policy, "actions", []), :ok)
    assert %{"state" => "delivered", "attempt" => 1, "receipt" => %{"writes" => 1}} = delivered
    assert {:ok, %{"writes" => 1}} = Outbox.receipt(entry["id"])
  end

  test "K74-AC4 a stop after the claim stays unresolved, and other work goes on", %{
    entry: entry,
    intent: intent,
    policy: policy
  } do
    claim = %{entry | "state" => "claimed", "attempt" => 1}

    {:ok, _} =
      LocalJournal.update(:outbox, intent["workspace"], &{:ok, %{&1 | "entries" => [claim]}})

    {:ok, _} = Outbox.enqueue(%{intent | "repository" => "example/web"}, policy)
    restart()

    # Koba cannot know if the first program still works, so it sends nothing again.
    assert {:ok, [^claim, %{"state" => "queued"}]} = Outbox.drain(policy, :offline)
    assert {:ok, [^claim, %{"state" => "queued"}]} = Outbox.read(intent["workspace"])
    assert {:ok, [^claim, %{"state" => "delivered"}]} = Outbox.drain(policy, :ok)
    assert {:error, :not_found} = Outbox.receipt(entry["id"])

    assert {:ok, receipt} = Fixture.deliver(claim, :ok)

    assert {:ok, [%{"state" => "delivered", "receipt" => ^receipt}, _]} =
             Outbox.drain(policy, :ok)
  end
end
