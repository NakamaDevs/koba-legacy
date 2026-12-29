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

  test "K50-AC5 another device changes nothing", %{conn: conn} do
    {:ok, view, _} = live(%{conn | host: "evil.example"}, ~p"/models")
    refute has_element?(view, "#models-form button")
    render_submit(view, "save", %{"models" => %{"2" => "haiku"}})
    assert Work.setting().models == %{}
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
