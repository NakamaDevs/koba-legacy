defmodule KobaWeb.TryTextLiveTest do
  @moduledoc "The saved text of the tab of an older try, on the page of a ticket (#72)."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{Observer, Repo, Work}
  alias Koba.Tickets.Issue
  alias Koba.Work.{Attempts, Run, TabText}

  @page "/tickets/example/repo/1"
  @now ~U[2026-12-26 10:00:00Z]

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    agents!()

    issue = %Issue{
      number: 1,
      title: "Synthetic",
      url: "https://example.test/issues/1",
      created_at: ~U[2026-12-14 08:00:00Z],
      board_status: "Todo",
      comments: []
    }

    :ok = Observer.observe("example/repo", fn _ -> {:ok, %{issues: [issue], tags: []}} end)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "1",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".worktrees/GH-1-synthetic",
        branch: "feat/GH-1-synthetic",
        state: "working",
        started_at: @now,
        changed_at: @now
      })

    {:ok, first} = Attempts.start(run, [], 10, "claude", state: "done")
    {:ok, second} = Attempts.start(run, [first], 10, "claude", state: "working")
    %{conn: %{conn | host: "localhost"}, run: run, first: first, second: second}
  end

  defp save!(run, attempt, stamp, text) do
    folder = Path.join([Work.home(), ".koba/runs", run.id, attempt.id])
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, "tab-#{stamp}.txt"), text)
  end

  test "an older try shows the text of its tab, and the text is not HTML", context do
    %{conn: conn, run: run, first: first, second: second} = context
    save!(run, first, 1_798_581_531, "Read the plan\n<b id=\"unsafe\">bold</b>\n")

    {:ok, view, _html} = live(conn, @page)

    assert has_element?(view, "[data-try-text=\"#{first.id}\"] pre", "Read the plan")
    assert has_element?(view, "[data-try-text=\"#{first.id}\"] summary", "10 Review")
    refute has_element?(view, "#unsafe")
    assert render(view) =~ "&lt;b id=&quot;unsafe&quot;&gt;bold&lt;/b&gt;"
    refute has_element?(view, "[data-try-text=\"#{second.id}\"]")
  end

  test "a long text shows only its end, and the page says so", %{run: run, first: first} do
    save!(run, first, 1_798_581_531, "the start" <> String.duplicate("x", 30_000) <> "the end")

    assert [%{text: text, cut?: true, at: at}] = TabText.list(run, first)
    assert byte_size(text) == 20_000
    assert String.ends_with?(text, "the end")
    assert at == DateTime.from_unix!(1_798_581_531)
  end

  test "a try has at most the three newest texts, and a wrong file name is not read", context do
    %{run: run, first: first} = context
    for stamp <- 1..5, do: save!(run, first, stamp, "text #{stamp}")
    save!(run, first, "other", "not a tab")

    assert ["text 3", "text 4", "text 5"] = Enum.map(TabText.list(run, first), & &1.text)
    assert TabText.list(%{run | server: "other"}, first) == []
  end
end
