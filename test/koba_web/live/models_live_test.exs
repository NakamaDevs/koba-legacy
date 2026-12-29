defmodule KobaWeb.ModelsLiveTest do
  @moduledoc "The page of the models. See `docs/specs/k50-model-of-a-step.md`."
  use KobaWeb.ConnCase, async: false

  import Koba.AgentFixture
  import Phoenix.LiveViewTest

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempts, Run}

  setup %{conn: conn} do
    start_supervised!(Koba.Jido)
    agents!()
    %{conn: %{conn | host: "localhost"}}
  end

  test "K50-AC5 the owner selects a model for a step", %{conn: conn} do
    {:ok, agents, _} = live(conn, ~p"/agents")
    assert has_element?(agents, "a[href='/models']", "Models")

    {:ok, view, _} = live(conn, ~p"/models")
    # Nothing is set, and a step without Claude is not in the list.
    refute has_element?(view, "#models-form option[selected]")
    refute has_element?(view, "#model-13")
    assert has_element?(view, "#models-report", "No step with Claude ended yet")

    fields = %{models: %{"2" => "haiku", "fix" => "sonnet", "better" => "opus"}}
    view |> form("#models-form", Map.put(fields, :short_reviews, "true")) |> render_submit()
    assert %{short_reviews: true, models: models} = Work.setting()
    assert models == %{"2" => "haiku", "fix" => "sonnet", "better" => "opus"}

    {:ok, view, _} = live(conn, ~p"/models")
    assert has_element?(view, "#model-2 option[value=haiku][selected]")
    assert has_element?(view, "#models-form [name=short_reviews][checked]")
    render_submit(view, "save", %{"models" => %{"2" => "other"}})
    assert has_element?(view, "#flash-group", "does not know this model")
    assert Work.setting().models == models
  end

  test "K70-AC6 configure a profile and inspect a step without starting an agent", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/models")
    assert has_element?(view, "#profile-form")

    view
    |> form("#profile-form",
      profile: %{
        id: "review",
        adapter: "claude-code",
        account: "default",
        node: "local",
        models: ["haiku"],
        actions: ["claude", "inspect"],
        reserve: "25",
        resume: "never"
      }
    )
    |> render_submit()

    assert has_element?(view, "[data-profile=review]", "Claude Code")

    view
    |> form("#profile-policy", policy: %{scope: "", ids: ["review"], budget: "100"})
    |> render_submit()

    view
    |> form("#profile-preview",
      request: %{
        repository: "example/repo",
        number: "12",
        kind: "claude",
        step: "2",
        node: "local"
      }
    )
    |> render_submit()

    assert has_element?(view, "#profile-choice", "No eligible profile")
    assert has_element?(view, "[data-exclusion=review]", "Unknown")
    assert Work.runs("example/repo", 12) == []
  end

  test "K58 K70 a known clone leads to one local save and a step preview", %{conn: conn} do
    :ok =
      Koba.Workspace.observe(
        fn ->
          %{
            repositories: [
              %{
                "path" => "repo",
                "repository" => "example/repo",
                "parent" => nil,
                "submodule" => false,
                "meta" => true,
                "worktrees" => 0,
                "commits" => %{}
              }
            ],
            tickets: %{}
          }
        end,
        fn -> {:ok, []} end
      )

    now = DateTime.utc_now(:second)

    Koba.ApiFixture.run!(1, [finished_at: now], [
      {2, "claude", "done", [asked_model: "haiku", model: "claude-haiku-4-5", finished_at: now]}
    ])

    {:ok, repos, _} = live(conn, ~p"/repositories")

    {:ok, view, _} =
      repos |> element("#repository-repo a", "Models") |> render_click() |> follow_redirect(conn)

    assert has_element?(view, "#local-profile", "example/repo")
    assert has_element?(view, "#local-profile", "haiku")
    # #101: Codex has a runner now. The first profile is not for it, and the page says why.
    assert has_element?(view, "#provider-codex", "Codex is not signed in with a subscription")
    refute has_element?(view, "#provider-codex", "No verified runner")
    assert has_element?(view, "#provider-cursor", "Manual")
    assert Koba.Work.Profiles.list() == []
    view |> form("#local-profile", setup: %{budget: "100"}) |> render_submit()

    assert has_element?(view, "#profile-preview option[selected]", "example/repo")
    refute has_element?(view, "#local-profile")
    view |> form("#profile-preview", request: %{number: "12", step: "2"}) |> render_submit()
    assert has_element?(view, "#profile-choice", "haiku")
    assert has_element?(view, "#profile-choice", "Supported CLI")
    assert Work.runs("example/repo", 12) == []
  end

  test "K70 an unknown local model has a reason before a profile exists", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/models")
    assert has_element?(view, "#provider-claude-code", "No recent result")
    refute has_element?(view, "#local-profile")

    render_submit(view, "setup-local", %{
      "setup" => %{"repository" => "example/repo", "model" => "haiku", "budget" => "100"}
    })

    assert Koba.Work.Profiles.list() == []
  end

  test "K50-AC5 another device changes nothing", %{conn: conn} do
    {:ok, view, _} = live(%{conn | host: "evil.example"}, ~p"/models")
    refute has_element?(view, "#models-form button")
    refute has_element?(view, "#profile-form")
    refute has_element?(view, "#local-profile")
    render_submit(view, "setup-local", %{"setup" => %{"model" => "haiku", "budget" => "100"}})
    render_submit(view, "save-profile", %{"profile" => %{"id" => "other"}})
    assert Koba.Work.Profiles.list() == []
    render_submit(view, "save", %{"models" => %{"2" => "haiku"}})
    assert Work.setting().models == %{}
  end

  test "K70 an unknown repository link cannot fall back to a different clone", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/models?repo=example/unknown")
    assert has_element?(view, "#profile-repository-error")
    refute has_element?(view, "#local-profile")
  end

  test "K50-AC7 the report has a row for each step and model", %{conn: conn} do
    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: "1",
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".worktrees/GH-1",
        branch: "feat/GH-1",
        started_at: now,
        changed_at: now,
        finished_at: now
      })

    tries = [
      {"failed", [model: "claude-haiku-4-5", cost: 0.25, worked: 60]},
      {"done", [model: "claude-opus-4-8", cost: 1.5, worked: 4000]}
    ]

    for {state, more} <- tries, reduce: [] do
      attempts ->
        fields = [state: state, finished_at: now] ++ more
        {:ok, attempt} = Attempts.start(run, attempts, 2, "claude", fields)
        attempts ++ [attempt]
    end

    {:ok, view, _} = live(conn, ~p"/models")
    assert has_element?(view, "[data-row='2 claude-haiku-4-5']", "$0.25")
    assert has_element?(view, "[data-row='2 claude-opus-4-8']", "1 h 6 min")
  end
end
