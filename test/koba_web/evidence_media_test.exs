defmodule KobaWeb.EvidenceMediaTest do
  use KobaWeb.ConnCase, async: false
  import Koba.ApiFixture
  import Koba.GitFixture
  import Phoenix.LiveViewTest

  alias Koba.Work.Attempts

  setup {Koba.FolderFixture, :folder}

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
       )
  @movie <<0, 0, 0, 24, "ftypisom", 0, 0, 0, 0, "isommp42">>
  @ticket "/tickets/example/repo/7"

  setup %{tmp_dir: root, conn: conn} do
    start_supervised!(Koba.Jido)
    observe!([issue(7), issue(8)])
    previous = Application.fetch_env!(:koba, :workspace)
    Application.put_env(:koba, :workspace, root)
    on_exit(fn -> Application.put_env(:koba, :workspace, previous) end)
    dir = Path.join(root, "repo")
    files = Path.join(dir, "evidence")
    File.mkdir_p!(files)
    git!(dir, ~w(init))
    File.write!(Path.join(files, "still.png"), @png)
    File.write!(Path.join(files, "clip.mp4"), @movie)
    File.write!(Path.join(files, "wrong.png"), "<html>wrong type</html>")
    File.ln_s!("still.png", Path.join(files, "link.png"))
    git!(dir, ~w(add evidence))
    git!(dir, ~w(commit -m sample))
    sha = git!(dir, ~w(rev-parse HEAD))
    repos = [%{"path" => "repo", "repository" => "example/repo", "submodule" => false}]

    :ok =
      Koba.Workspace.observe(fn -> %{repositories: repos, tickets: %{}} end, fn -> {:ok, []} end)

    File.write!(Path.join(files, "still.png"), "changed")

    artifacts =
      for {kind, path} <- [
            {"screenshot", "evidence/still.png"},
            {"demo", "evidence/clip.mp4"},
            {"screenshot", "evidence/wrong.png"},
            {"screenshot", "evidence/link.png"},
            {"screenshot", "https://example.test/image.png"},
            {"screenshot", "evidence/../still.png"},
            {"demo", "evidence/still.png"}
          ] do
        %{"ref" => path, "label" => "Result", "kind" => kind}
      end

    data = %{"artifacts" => artifacts, "commit" => sha, "summary" => "Recovered import"}

    run =
      run!(7, [mode: "steps"], [
        {7, "claude", "done", [handoff: data, finished_at: DateTime.utc_now(:second)]}
      ])

    [a] = Attempts.list(run)
    %{base: @ticket <> "/evidence/#{run.id}/#{a.id}/", conn: %{conn | host: "localhost"}}
  end

  test "K64-AC5 Work and the ticket embed only pinned local media", %{conn: conn, base: base} do
    for path <- [@ticket, "/?cycle=all&item=example%2Frepo%2F7"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#result-items img[src='#{base}0'][loading=lazy]")
      assert has_element?(view, "#result-items video[src='#{base}1'][controls][preload=none]")
      refute has_element?(view, "#result-items img[src^=https]")
      refute has_element?(view, "#result-items video[autoplay]")
    end

    response = get(conn, base <> "0")
    assert response(response, 200) == @png
    assert get_resp_header(response, "content-type") == ["image/png"]
    assert get_resp_header(response, "cache-control") == ["private, no-store"]
    assert get_resp_header(response, "cross-origin-resource-policy") == ["same-origin"]
  end

  test "K82-AC9 open the last video in one tap without issuing a command", %{
    conn: conn,
    base: base
  } do
    previous = Application.get_env(:koba, :preview_read_only, false)
    Application.put_env(:koba, :preview_read_only, true)
    on_exit(fn -> Application.put_env(:koba, :preview_read_only, previous) end)

    for path <- ["/", @ticket, "/?item=example%2Frepo%2F7"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#watch-demo video[src='#{base}1'][controls][preload=none]")
      refute has_element?(view, "[phx-click=work-open]")
      refute has_element?(view, "#watch-demo video[autoplay]")
    end

    {:ok, view, _} = live(conn, "/?item=example%2Frepo%2F8")
    refute has_element?(view, "#watch-demo")
  end

  test "K64-AC5 a viewer can seek and resume the recording", %{conn: conn, base: base} do
    for {range, result} <- [{"4-7", "ftyp"}, {"20-", "mp42"}, {"-4", "mp42"}, {"21-50", "p42"}] do
      part = conn |> put_req_header("range", "bytes=" <> range) |> get(base <> "1")
      assert response(part, 206) == result
      assert get_resp_header(part, "content-type") == ["video/mp4"]
      assert [_] = get_resp_header(part, "content-range")
    end

    for range <- ["31-40", "4-1", "0-3,9-10", "-0", "99", String.duplicate("0", 90)] do
      assert response(conn |> put_req_header("range", "bytes=" <> range) |> get(base <> "1"), 416) ==
               ""
    end
  end

  test "K64-AC5 no unpinned content, path, cross-origin or foreign tickets", %{
    conn: conn,
    base: base
  } do
    for id <- ~w(2 3 4 5 6 9 -1 9k 9999999) do
      assert response(get(conn, base <> id), 404) == ""
    end

    other = String.replace(base, "/7/", "/8/")
    assert response(get(conn, other <> "0"), 404) == ""
    assert response(get(conn, @ticket <> "/evidence/bad/bad/0"), 404) == ""

    assert response(
             conn |> put_req_header("sec-fetch-site", "cross-site") |> get(base <> "0"),
             403
           ) == ""

    assert response(get(%{conn | remote_ip: {192, 0, 2, 2}}, base <> "0"), 403) == ""
  end
end
