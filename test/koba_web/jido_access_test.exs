defmodule KobaWeb.JidoAccessTest do
  # Not async: the server mode is for the complete program.
  use KobaWeb.ConnCase, async: false

  import Koba.ServerFixture
  import Phoenix.LiveViewTest

  @paths ~w(/jido /studio /studio/agents /studio/agents/example%2Frepo%231
            /studio/agents/example%2Frepo%231/turns)

  defp status(conn, path), do: conn |> get(path) |> Map.fetch!(:status)

  test "K45-AC6 on a server, the owner gets 404, and the menu has no link", %{conn: conn} do
    server!()
    owner = visitor(conn, session!())
    for path <- @paths, do: assert(owner |> get(path) |> response(404))

    {:ok, view, _html} = live(owner, "/tickets")
    assert has_element?(view, "nav a[href='/sign-ins']")
    refute has_element?(view, "nav a[href='/jido']")
    refute has_element?(view, "a[href^='/studio']")
  end

  test "K45-AC6 on a server, a visitor without a session goes to the sign-in", %{conn: conn} do
    server!()
    assert %{status: 302} = tickets = get(visitor(conn), "/tickets")
    ["/sign-in?" <> _] = get_resp_header(tickets, "location")

    for path <- @paths do
      answer = get(visitor(conn), path)
      assert {answer.status, answer.resp_body} == {302, ""}
      assert ["/sign-in?" <> _] = get_resp_header(answer, "location")
    end
  end

  test "K45-AC8 each kind of visitor gets the same answer as for the tickets", %{conn: conn} do
    person = [
      {"x-forwarded-for", "100.64.0.9"},
      {"tailscale-user-login", "owner@example.test"}
    ]

    visitors = [
      {"localhost", []},
      {"127.0.0.1", []},
      {"computer.example.ts.net", person},
      {"computer.example.ts.net", Enum.take(person, 1)},
      {"evil.example", []}
    ]

    for {host, headers} <- visitors, path <- @paths do
      visitor =
        Enum.reduce(headers, %{conn | host: host}, fn {name, value}, conn ->
          put_req_header(conn, name, value)
        end)

      assert {path, status(visitor, path)} == {path, status(visitor, "/tickets")}
    end

    assert status(conn, "/jido") == 200
  end
end
