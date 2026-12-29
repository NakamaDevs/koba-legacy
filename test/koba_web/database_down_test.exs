defmodule KobaWeb.DatabaseDownTest do
  use KobaWeb.ConnCase, async: false

  alias Koba.Database

  setup do
    on_exit(fn -> Database.answers(true) end)
  end

  test "K46-AC5 the page says it, and loads itself again", %{conn: conn} do
    Database.answers(false)
    page = get(conn, "/")
    text = html_response(page, 503)
    document = LazyHTML.from_document(text)
    assert document |> LazyHTML.query("#database-down") |> LazyHTML.text() =~ "does not answer"
    assert Enum.count(LazyHTML.query(document, "meta[http-equiv=refresh]")) == 1
    assert get_resp_header(page, "cache-control") == ["no-store"]

    # A hook of an agent has its usual answer.
    assert conn |> post("/hooks/agents/wrong") |> response(404)

    Database.answers(true)
    assert conn |> get("/") |> html_response(200)
  end
end
