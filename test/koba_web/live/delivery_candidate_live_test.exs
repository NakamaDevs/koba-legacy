defmodule KobaWeb.DeliveryCandidateLiveTest do
  use KobaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Koba.ApiFixture

  alias Koba.Delivery.Targets

  test "K69-AC12 the ticket page and the API keep the working version of a failed candidate", %{
    conn: conn
  } do
    start_supervised!(Koba.Jido)
    observe!([issue(7)])
    {policy, receipts} = Targets.demo_inputs("example/repo", 7)
    next = %{policy | "revision" => String.duplicate("c", 40), "version" => "2.0.0"}

    failed =
      Map.merge(List.last(receipts), %{
        "id" => "server-2-failed",
        "destination" => "server",
        "revision" => next["revision"],
        "version" => "2.0.0"
      })

    at = ~U[2026-01-02 10:00:00Z]

    programs =
      for {state, status, config, events} <- [
            {"done", 0, policy, receipts},
            {"failed", 1, next, [failed]}
          ] do
        proof = %{
          "status" => status,
          "commit" => config["revision"],
          "delivery_policy" => config,
          "delivery_receipts" => events
        }

        {9, "program", state, [finished_at: at, proof: proof]}
      end

    run!(7, [mode: "steps", state: "stopped", finished_at: at], programs)
    {:ok, view, _} = live(conn, "/tickets/example/repo/7")
    server = "#delivery-targets [data-target=server]"
    assert has_element?(view, "#{server} [data-candidate]", "Candidate 2.0.0")
    assert has_element?(view, "#{server} [data-candidate]", "Failed")
    assert has_element?(view, "#{server} [data-working]", "1.0.0")
    assert has_element?(view, "#{server} [data-working]", "Receipt server-accepted")
    assert has_element?(view, "[data-target=store] [data-review]", "In review")
    assert has_element?(view, "[data-target=homebrew] [data-working]", "Unknown")
    refute has_element?(view, "#delivery-targets [data-verified]")

    assert {:ok, ticket} =
             Koba.Api.Pages.read(%{
               "name" => "ticket",
               "repository" => "example/repo",
               "number" => 7
             })

    assert [%{"id" => "server"} = row | _] = ticket.parts["destinations"]
    assert %{"status" => "failed", "working_version" => "1.0.0"} = row
  end
end
