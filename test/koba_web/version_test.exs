defmodule KobaWeb.VersionTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  test "K51-AC11 each page shows the version, and that this is a development copy", %{conn: conn} do
    for path <- ["/", "/tasks", "/tickets"] do
      {:ok, view, _html} = live(conn, path)
      version = Application.spec(:koba, :vsn)
      assert has_element?(view, "#koba-version", "Koba #{version}, development copy")
    end
  end

  test "K51 a program in another repository does not get the Erlang of the release" do
    path = System.get_env("PATH")

    on_exit(fn ->
      System.put_env("PATH", path)
      System.delete_env("RELEASE_ROOT")
    end)

    System.put_env("RELEASE_ROOT", "/example/versions/1")
    System.put_env("PATH", "/example/versions/1/erts-16/bin:/example/versions/10/bin:/usr/bin")

    assert List.keyfind(Koba.Work.environment(), "PATH", 0) ==
             {"PATH", "/example/versions/10/bin:/usr/bin"}
  end
end
