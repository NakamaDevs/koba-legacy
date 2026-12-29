defmodule KobaWeb.EvidenceProofTest do
  @moduledoc "The proof of one attempt, from a clean preview. See K62 and K64."
  use KobaWeb.ConnCase, async: false
  import Koba.ApiFixture
  import Koba.GitFixture
  import Phoenix.LiveViewTest

  alias Koba.{Repo, Workspace}
  alias Koba.Work.{Attempts, History, Media, Run}

  setup {Koba.FolderFixture, :folder}

  @run "2798c32b-973c-41d1-b4c7-71084a547564"
  @ticket "/tickets/example/orbit/41"
  @results Path.expand("evidence/gh119/results.exs")
  @demo Path.expand("evidence/gh119/demo")

  setup %{tmp_dir: root, conn: conn} do
    start_supervised!(Koba.Jido)

    for {name, value} <- [workspace: root, preview_media: nil] do
      previous = Application.get_env(:koba, name)
      Application.put_env(:koba, name, value)
      on_exit(fn -> Application.put_env(:koba, name, previous) end)
    end

    observe!("example/orbit", [issue(41), issue(42)])
    observe!("example/atlas", [issue(41)])

    repos =
      for name <- ~w(orbit atlas),
          do: %{"path" => name, "repository" => "example/#{name}", "submodule" => false}

    :ok = Workspace.observe(fn -> %{repositories: repos, tickets: %{}} end, fn -> {:ok, []} end)
    %{conn: %{conn | host: "localhost"}, dir: Path.join(root, "orbit")}
  end

  defp load! do
    ExUnit.CaptureIO.capture_io(fn -> Code.eval_file(@results) end)
    passing()
  end

  defp passing do
    Repo.get!(Run, @run)
    |> Attempts.list()
    |> Enum.find(&(&1.step == 9 and &1.kind == "program" and &1.state == "done"))
  end

  defp base(attempt, ticket \\ @ticket), do: "#{ticket}/evidence/#{attempt.run_id}/#{attempt.id}/"

  test "K64-AC5 the preview binds a real recording to its passing attempt", %{
    conn: conn,
    dir: dir
  } do
    attempt = load!()
    assert attempt.proof["commit"] == git!(dir, ~w(rev-parse HEAD))
    assert attempt.proof["status"] == 0

    movie = conn |> get(base(attempt) <> "1") |> response(200)
    assert movie == File.read!(Path.join(@demo, "demo.mp4"))
    assert byte_size(movie) in 10_000..2_000_000
    assert movie =~ "avc1"
    {moov, _} = :binary.match(movie, "moov")
    {mdat, _} = :binary.match(movie, "mdat")
    assert moov < mdat

    assert conn |> get(base(attempt) <> "0") |> response(200) ==
             File.read!(Path.join(@demo, "result.png"))

    for path <- [@ticket, "/?cycle=all&view=all&item=example%2Forbit%2F41"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#watch-demo video[src='#{base(attempt)}1'][controls]")
    end

    # The same files give the same revision, and other saved fields stay.
    Attempts.update(attempt, handoff: Map.put(attempt.handoff, "note", "keep"))
    again = load!()
    assert again.id == attempt.id
    assert again.proof == attempt.proof
    assert again.handoff["note"] == "keep"
    assert git!(dir, ~w(rev-list --count HEAD)) == "1"
  end

  test "K64-AC5 a new recording binds a new revision to the synthetic attempt only", %{
    conn: conn,
    dir: dir,
    tmp_dir: root
  } do
    old = load!()
    others = Repo.get!(Run, @run) |> Attempts.list() |> Enum.reject(&(&1.id == old.id))
    real = run!(41, [repository: "example/orbit"], [{9, "program", "done", []}])
    before = Attempts.list(real)

    media = Path.join(root, "media")
    File.mkdir_p!(media)
    File.cp!(Path.join(@demo, "demo.mp4"), Path.join(media, "demo.mp4"))
    File.write!(Path.join(media, "result.png"), <<137, "PNG", 13, 10, 26, 10, "new">>)
    Application.put_env(:koba, :preview_media, media)

    new = load!()
    assert new.id == old.id
    refute new.proof["commit"] == old.proof["commit"]
    assert git!(dir, ~w(rev-list --count HEAD)) == "2"
    assert conn |> get(base(new) <> "0") |> response(200) =~ "new"

    assert Repo.get!(Run, @run) |> Attempts.list() |> Enum.reject(&(&1.id == old.id)) == others
    assert Attempts.list(real) == before
  end

  test "K64-AC5 the preview without a recording claims no demo", %{tmp_dir: root, conn: conn} do
    Application.put_env(:koba, :preview_media, Path.join(root, "none"))
    attempt = load!()
    refute attempt.handoff["artifacts"]
    refute attempt.proof["commit"]
    {:ok, view, _} = live(conn, @ticket)
    refute has_element?(view, "#watch-demo")
  end

  test "K64-AC5 seek with the real server, and read only the headers", %{} do
    attempt = load!()
    bytes = File.read!(Path.join(@demo, "demo.mp4"))
    size = byte_size(bytes)
    url = "http://localhost:#{server!()}#{base(attempt)}1"
    ask = &Req.request!(url: url, method: &1, headers: &2, retry: false, decode_body: false)

    head = ask.(:head, [])
    assert head.status == 200
    assert head.body == ""
    assert Req.Response.get_header(head, "content-length") == [to_string(size)]
    assert Req.Response.get_header(head, "accept-ranges") == ["bytes"]

    middle = div(size, 2)

    for {range, start, length} <- [
          {"0-1", 0, 2},
          {"#{middle}-", middle, size - middle},
          {"-500", size - 500, 500},
          {"-#{size + 9}", 0, size}
        ] do
      part = ask.(:get, range: "bytes=" <> range)
      assert part.status == 206
      assert part.body == binary_part(bytes, start, length)

      assert Req.Response.get_header(part, "content-range") ==
               ["bytes #{start}-#{start + length - 1}/#{size}"]

      assert Req.Response.get_header(part, "content-length") == [to_string(length)]
      assert Req.Response.get_header(part, "cache-control") == ["private, no-store"]
      assert Req.Response.get_header(part, "x-content-type-options") == ["nosniff"]
    end

    past = ask.(:get, range: "bytes=#{size}-")
    assert past.status == 416
    assert Req.Response.get_header(past, "content-range") == ["bytes */#{size}"]
    assert Req.Response.get_header(past, "x-content-type-options") == ["nosniff"]
  end

  test "K64-AC5 the player says when a file cannot load", %{conn: conn} do
    attempt = load!()
    {:ok, view, _} = live(conn, @ticket <> "?run=#{@run}&attempt=#{attempt.id}")

    for {id, name} <- [
          {"featured-#{attempt.id}-1", "Recording"},
          {"clip-#{attempt.id}-1", "Recording"},
          {"still-#{attempt.id}-0", "Screenshot"}
        ] do
      assert has_element?(view, "##{id}[phx-hook$=Media][phx-update=ignore]")
      assert has_element?(view, "##{id} [role=alert][hidden]", name <> " unavailable")
      assert has_element?(view, "##{id} [role=alert] button[type=button]", "Try again")
    end
  end

  test "K64-AC4 no other run, attempt, ticket or repository reads the file", %{
    conn: conn,
    dir: dir,
    tmp_dir: root
  } do
    attempt = load!()
    git!(root, ["clone", "-q", dir, "atlas"])
    [failed] = Enum.filter(all_attempts(), &(&1.state == "failed"))
    other = run!(41, [repository: "example/atlas", clone: "atlas"], [{9, "program", "done", []}])
    [foreign] = Attempts.list(other)

    for path <- [
          base(attempt, "/tickets/example/atlas/41"),
          base(attempt, "/tickets/example/orbit/42"),
          "#{@ticket}/evidence/#{failed.run_id}/#{attempt.id}/",
          "#{@ticket}/evidence/#{@run}/#{failed.id}/",
          "#{@ticket}/evidence/#{@run}/#{foreign.id}/",
          "#{@ticket}/evidence/#{foreign.run_id}/#{foreign.id}/"
        ],
        index <- ~w(0 1) do
      assert conn |> get(path <> index) |> response(404) == ""
    end

    # The clone of another repository cannot stand in for the recorded clone.
    Repo.update!(Ecto.Changeset.change(Repo.get!(Run, @run), clone: "atlas"))
    assert conn |> get(base(attempt) <> "1") |> response(404) == ""
  end

  defp all_attempts do
    for run <- Koba.Work.runs("example/orbit", 41), attempt <- Attempts.list(run), do: attempt
  end

  test "K64-AC5 a page and a file of one ticket agree about the case of its name", %{} do
    attempt = load!()
    assert [_, _] = Koba.Work.runs("Example/Orbit", 41)
    assert {:ok, "video/mp4", _} = Media.read("Example/Orbit", "41", @run, attempt.id, "1")
  end

  test "K64-AC5 proof stays after the work files change, and not through a link", %{
    conn: conn,
    dir: dir
  } do
    attempt = load!()
    movie = File.read!(Path.join(@demo, "demo.mp4"))
    File.write!(Path.join(dir, "evidence/demo.mp4"), "changed")
    git!(dir, ~w(add evidence))
    git!(dir, ~w(commit -qm later))
    assert conn |> get(base(attempt) <> "1") |> response(200) == movie
    File.rm_rf!(Path.join(dir, "evidence"))
    stop_supervised!(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert conn |> get(base(attempt) <> "1") |> response(200) == movie

    unknown = Map.put(attempt.proof, "commit", String.duplicate("a", 40))
    Attempts.update(attempt, proof: unknown)
    assert conn |> get(base(attempt) <> "1") |> response(404) == ""
    Attempts.update(passing(), proof: attempt.proof)
    assert conn |> get(base(attempt) <> "1") |> response(200) == movie

    File.rename!(dir, dir <> "-moved")
    assert conn |> get(base(attempt) <> "1") |> response(404) == ""
    File.ln_s!(dir <> "-moved", dir)
    assert conn |> get(base(attempt) <> "1") |> response(404) == ""
  end

  test "K64-AC1 the attempts are in the order of their time", %{conn: conn} do
    now = DateTime.utc_now(:second)

    run =
      run!(42, [repository: "example/orbit", mode: "steps", engine: "flow"], [
        {9, "program", "failed", [turn: 1, old: true, proof: %{"status" => 1}]},
        {9, "program", "stopped", [turn: 2, finished_at: now]},
        {9, "program", "done", [turn: 3, proof: %{"status" => 0}]}
      ])

    [failed, stopped, third] = Attempts.list(run)
    page = "/tickets/example/orbit/42"
    {:ok, view, _} = live(conn, page <> "?run=#{run.id}&attempt=#{third.id}")
    assert has_element?(view, "#timeline-#{third.id}[aria-current=step]", "Try 3")
    assert has_element?(view, "#timeline-#{failed.id}", "Replaced")
    assert has_element?(view, "#timeline-#{stopped.id}[data-state=stopped]")
    refute has_element?(view, "#tries")

    # The first attempt is at the top, and the newest one is at the bottom.
    ids = for id <- [failed.id, stopped.id, third.id], do: "timeline-#{id}"
    assert shown(view) == ids
    assert shown(live(conn, page) |> elem(1)) == ids
  end

  test "K64-AC1 a long ticket opens at its newest attempts", %{conn: conn} do
    tries = for n <- 1..14, do: {9, "program", if(n < 14, do: "failed", else: "done"), []}
    run = run!(42, [repository: "example/orbit", mode: "steps"], tries)
    ids = for attempt <- Attempts.list(run), do: "timeline-#{attempt.id}"
    {:ok, view, _} = live(conn, "/tickets/example/orbit/42")
    assert shown(view) == Enum.take(ids, -12)
    refute has_element?(view, "#timeline-newer")
    view |> element("#evidence-timeline-box > #timeline-older:first-child") |> render_click()
    assert shown(view) == Enum.take(ids, 2)
    refute has_element?(view, "#timeline-older")
    view |> element("#evidence-timeline-box > #timeline-newer:last-child") |> render_click()
    assert shown(view) == Enum.take(ids, -12)
  end

  defp shown(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#evidence-timeline > li[data-state]")
    |> LazyHTML.attribute("id")
  end

  test "K62-AC1 pages keep their order when runs start in the same second" do
    fields = [
      repository: "example/orbit",
      state: "stopped",
      finished_at: ~U[2026-12-26 11:00:00Z]
    ]

    tries = for n <- 1..8, do: {9, "program", if(n < 8, do: "failed", else: "done"), []}
    one = run!(42, fields, tries)
    two = run!(42, fields, tries)
    rows = History.read([one, two])
    assert History.read([two, one]) == rows
    first = History.window(rows, %{})
    second = History.window(rows, %{"attempt" => first.next.id})
    assert Enum.map(first.rows ++ second.rows, & &1.id) == Enum.map(rows, & &1.id)
    stop_supervised!(Koba.Jido)
    start_supervised!(Koba.Jido)
    assert History.read(Koba.Work.runs("example/orbit", 42)) == rows
  end
end
