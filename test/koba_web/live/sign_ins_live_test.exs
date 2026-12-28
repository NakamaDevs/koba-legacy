defmodule KobaWeb.SignInsLiveTest do
  @moduledoc "The list of the sign-ins. See `docs/specs/k36-sign-in-to-the-server.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.ServerFixture
  import Phoenix.LiveViewTest

  alias Koba.SignIn

  defp try!(result, at) do
    {:ok, id} = SignIn.claim(Ecto.UUID.generate(), at)
    :ok = SignIn.finish(id, result, at)
  end

  test "K36-AC10 the page has the good try and the newest 100 others", %{conn: conn} do
    server!()
    start = DateTime.add(DateTime.utc_now(), -86_400)
    try!("signed_in", start)

    for n <- 1..150,
        do: try!(Enum.at(~w(refused no_access no_answer), rem(n, 3)), DateTime.add(start, n * 60))

    {:ok, view, _html} = conn |> visitor(session!()) |> live("/sign-ins")
    assert has_element?(view, "nav a[href='/sign-ins']", "Sign-ins")
    assert has_element?(view, "#sign-out[action='/sign-out'][method=post]")

    rows = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("[data-try]")
    texts = Enum.map(rows, &(&1 |> LazyHTML.text() |> String.replace(~r/\s+/, " ")))
    assert length(texts) == 101
    assert List.last(texts) =~ "Signed in"
    assert hd(texts) =~ Koba.Tasks.clock(DateTime.add(start, 150 * 60))

    for text <- ["Refused", "No access", "The service did not answer"],
        do: assert(Enum.any?(texts, &(&1 =~ text)))
  end
end
