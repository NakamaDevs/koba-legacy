defmodule KobaWeb.DeliveryTargetsComponentTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest

  defp row(id, fields) do
    Map.merge(
      %{
        "id" => id,
        "kind" => "server",
        "version" => "2.0.0",
        "candidate_version" => "2.0.0",
        "status" => "pending",
        "verification" => "pending",
        "working_version" => nil,
        "earlier_review" => nil
      },
      fields
    )
  end

  defp doc(rows) do
    result = %{last: nil, recovered: nil, workflow: nil, targets: rows}

    render_component(&KobaWeb.DeliveryComponents.outcome/1, result: result)
    |> LazyHTML.from_fragment()
  end

  defp text(doc, selector),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.split() |> Enum.join(" ")

  defp working do
    %{
      "working_version" => "1.0.0",
      "working_verification" => "reported",
      "working_receipt" => "site-accepted",
      "working_at" => "2026-01-02T10:00:00Z"
    }
  end

  test "K69-AC12 show the failed candidate apart from the last working version" do
    failed =
      Map.merge(working(), %{"status" => "failed", "reason" => "The server did not start."})

    review = %{
      "status" => "pending",
      "version" => nil,
      "earlier_review" => %{
        "version" => "1.0.0",
        "status" => "in_review",
        "recorded_at" => "2026-01-02T10:00:00Z"
      }
    }

    doc = doc([row("site", failed), row("shop", review)])
    assert text(doc, "[data-target=site] [data-candidate]") =~ "Candidate 2.0.0"
    assert text(doc, "[data-target=site] [data-candidate]") =~ "Failed"
    assert text(doc, "[data-target=site] [data-reason]") == "The server did not start."

    assert text(doc, "[data-target=site] [data-working]") ==
             "Last working version 1.0.0 · Reported · 2026-01-02 10:00 UTC · Receipt site-accepted"

    assert text(doc, "[data-target=shop] [data-candidate]") =~ "Candidate 2.0.0"
    assert text(doc, "[data-target=shop] [data-working]") == "Last working version Unknown"

    assert text(doc, "[data-target=shop] [data-review]") ==
             "Store 1.0.0 · In review · 2026-01-02 10:00 UTC"
  end

  test "K69-AC12 only a verified result has the success style" do
    for {status, verification} <- [
          {"reported", "reported"},
          {"accepted", "synthetic"},
          {"available", "pending"},
          {"rollback", "revoked"},
          {"unknown", nil}
        ] do
      doc = doc([row("site", %{"status" => status, "verification" => verification})])
      assert Enum.empty?(LazyHTML.query(doc, "[data-verified]"))
      refute LazyHTML.to_html(doc) =~ "emerald"
    end

    doc = doc([row("site", %{"status" => "reported", "verification" => "verified"})])
    assert text(doc, "[data-target=site] [data-verified]") == "Verified · Server"
    sample = %{"status" => "reported", "verification" => "verified", "source" => "synthetic"}
    assert Enum.empty?(LazyHTML.query(doc([row("site", sample)]), "[data-verified]"))
  end
end
