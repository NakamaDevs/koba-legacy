defmodule KobaWeb.NavigationTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Koba.ServerFixture

  test "K55-AC1 a list has one current link and separates work from configuration", %{conn: conn} do
    for path <- ~w(/ /tickets /repositories /map /notifications) do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#context-nav a[aria-current=page][href='#{path}']")
      assert view |> element("#main-nav a[aria-current=page]") |> render()
      assert has_element?(view, "#more-pages a[href='/agents']")
      assert has_element?(view, "#daily-links a[href='/tasks']")
      assert has_element?(view, "#menu-button[popovertarget=more-pages]")
      assert has_element?(view, "#more-pages[popover=auto] a[href='/models']")
      assert has_element?(view, "#more-pages a[href='/steps']")
      assert has_element?(view, "#more-pages a[href='/computers']")
      assert has_element?(view, "#more-pages a[href='/repository-tasks']")
    end
  end

  test "K55-AC1 Overview has the same layout as the other pages", %{conn: conn} do
    layout = fn path ->
      page = conn |> get(path) |> html_response(200) |> LazyHTML.from_document()

      for part <- ["#main-nav", "#main-nav > a", "#main-nav > a > span", "#page", "#page > aside"],
          do: {part, page |> LazyHTML.query(part) |> LazyHTML.attribute("class")}
    end

    assert [_ | _] = overview = layout.("/")
    assert Enum.all?(overview, fn {_, classes} -> length(classes) == 1 end)
    assert overview == layout.("/tickets")
  end

  test "K55-AC1 the menu groups work, tasks, history, setup and computers", %{conn: conn} do
    {:ok, view, _} = live(%{conn | host: "localhost"}, "/sessions")

    groups = fn page ->
      page
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#more-pages section > p")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    end

    assert groups.(view) == ~w(Work Tasks History Settings Computers)

    # The phone bar and the list of all pages mark the group and the page. The desktop list does the same.
    assert has_element?(view, "#daily-links a[aria-current=page][href='/releases']", "History")
    assert has_element?(view, "#more-pages a[aria-current=true][href='/sessions']")

    assert has_element?(
             view,
             "#context-nav[aria-label=History] a[aria-current=page][href='/sessions']"
           )

    for path <- ~w(/releases /runs-review /slow) do
      assert has_element?(view, "#context-nav a[href='#{path}']")
    end

    start_supervised!(Koba.Computers.Connections)
    {:ok, view, _} = live(%{conn | host: "localhost"}, "/computers")
    assert has_element?(view, "#daily-links a[aria-current=page][href='/computers']", "Computers")
    assert has_element?(view, "#more-pages a[aria-current=true][href='/computers']")
    assert has_element?(view, "#context-nav[aria-label=Computers] a[aria-current=page]")
    refute has_element?(view, "#context-nav a[href='/settings']")
  end

  test "K55-AC2 a local owner can find saved sessions", %{conn: conn} do
    {:ok, view, _} = live(%{conn | host: "localhost"}, "/")
    assert has_element?(view, "#more-pages a[href='/sessions']", "Sessions")
    refute has_element?(view, "#main-nav a[href='/sign-ins']")
    refute has_element?(view, "#sign-out")
  end

  test "K55-AC2 the server has sign-ins instead of local transcripts", %{conn: conn} do
    server!()
    {:ok, view, _} = conn |> visitor(session!()) |> live("/sign-ins")
    assert has_element?(view, "#context-nav a[aria-current=page][href='/sign-ins']")
    assert has_element?(view, "#sign-out")
    refute has_element?(view, "#main-nav a[href='/sessions']")
  end
end
