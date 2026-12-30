defmodule KobaWeb.OutboxLiveTest do
  @moduledoc "The page Outbox shows the revision and the expected state of each write (#141)."
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.Outbox.Write
  alias Koba.Repo

  @now ~U[2026-12-30 10:00:00Z]

  defp write!(fields) do
    Repo.insert!(
      struct!(
        Write,
        Map.merge(
          %{
            kind: "tracker",
            repository: "example/repo",
            ticket: "7",
            action: "status",
            payload: %{"status" => "In Progress"},
            next_at: @now
          },
          fields
        )
      )
    )
  end

  test "the detail of a write has its revision, its expected state, and the text of a conflict",
       %{
         conn: conn
       } do
    conflict =
      write!(%{
        key: "synthetic:1",
        state: "conflict",
        revision: 2,
        reason: "The tracker changed after Koba read it: status was Todo, and it is Done.",
        expected: %{"issue" => "OPEN", "status" => "Todo", "read_at" => "2026-12-30T09:00:00Z"}
      })

    waits = write!(%{key: "synthetic:2", ticket: "8"})

    {:ok, view, _html} = live(%{conn | host: "localhost"}, "/outbox")

    detail = "#outbox-detail-#{conflict.id}"
    assert has_element?(view, "#{detail} [data-revision='2']")
    assert has_element?(view, "#{detail} [data-expected]", "Board status: Todo")
    assert has_element?(view, "#{detail} [data-expected]", "Issue: OPEN")
    assert has_element?(view, "#{detail} [data-expected]", "Read at")
    assert has_element?(view, "#outbox-#{conflict.id} [data-conflict]", "status was Todo")

    detail = "#outbox-detail-#{waits.id}"
    assert has_element?(view, "#{detail} [data-revision='1']")

    assert has_element?(
             view,
             "#{detail} [data-expected]",
             "Koba did not read the destination yet."
           )

    refute has_element?(view, "#outbox-#{waits.id} [data-conflict]")
  end
end
