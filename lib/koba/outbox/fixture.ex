defmodule Koba.Outbox.Fixture do
  @moduledoc "A durable test destination. This adapter cannot contact Git, a tracker or a network."

  alias Koba.LocalJournal

  def receipt(id), do: LocalJournal.read(:fixture, id)

  def lookup(_id, :offline), do: {:error, :unavailable}
  def lookup(id, _mode), do: receipt(id)

  def deliver(_entry, mode) when mode in [:offline, :lost_before], do: {:error, :unknown}

  def deliver(entry, mode) when mode in [:ok, :lost_after, :conflict] do
    receipt = build(entry, mode)

    result =
      LocalJournal.update(:fixture, entry["id"], fn
        data when data == %{} -> {:ok, receipt}
        existing -> {:ok, existing}
      end)

    if mode == :lost_after, do: {:error, :unknown}, else: result
  end

  def build(entry, mode) do
    intent = entry["intent"]
    digest = if mode == :conflict, do: String.duplicate("0", 64), else: intent["digest"]

    %{
      "id" => entry["id"],
      "workspace" => intent["workspace"],
      "repository" => intent["repository"],
      "revision" => intent["revision"],
      "digest" => digest,
      "writes" => 1,
      "source" => "fixture"
    }
  end
end
