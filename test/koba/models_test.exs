defmodule Koba.ModelsTest do
  @moduledoc "The model of each step. See `docs/specs/k50-model-of-a-step.md`."
  use Koba.DataCase, async: false

  alias Koba.{Repo, Work}
  alias Koba.Work.{Attempt, Attempts, Models, Run}

  @said [%{"event" => "UserPromptSubmit"}]
  @models %{"2" => "haiku", "7" => "sonnet", "10" => "haiku", "11" => "haiku", "16" => "haiku"}
          |> Map.merge(%{"fix" => "haiku", "better" => "opus"})

  # Each try has the step, the kind, the state, and other fields.
  defp tries(list) do
    for {{step, kind, state, more}, position} <- Enum.with_index(list, 1),
        do:
          struct!(
            %Attempt{position: position, step: step, kind: kind, state: state, events: @said},
            more
          )
  end

  defp missing(step, name \\ "criteria"),
    do: [proof: %{"missing" => [%{"name" => name, "step" => step, "text" => "It is missing"}]}]

  defp next(list, step, kind \\ "claude", models \\ @models),
    do: Models.choose(models, tries(list), step, kind)

  test "K50-AC1 without a setting, there is no model, also after a failure" do
    assert next([], 2, "claude", %{}) == nil
    failed = [{2, "claude", "failed", []}]
    assert next(failed, 2, "claude", %{}) == nil
    assert next(failed, 2, "claude", %{"better" => "opus"}) == nil
    # Without a better model, the default of Claude Code is the better one.
    assert next(failed, 2, "claude", %{"2" => "haiku"}) == nil
  end

  test "K50-AC3 a failed try gives the better model until the step ends well" do
    assert next([], 2) == "haiku"
    assert next([{2, "claude", "failed", []}], 2) == "opus"
    assert next([{2, "claude", "failed", []}, {2, "claude", "failed", []}], 2) == "opus"
    # A failure of another step does not count.
    assert next([{3, "claude", "failed", []}], 2) == "haiku"
    good = [{2, "claude", "failed", []}, {2, "claude", "done", []}]
    assert next(good, 2) == "haiku"
    # The owner started the step again.
    assert next([{2, "claude", "failed", [old: true]}], 2) == "haiku"
  end

  test "K50-AC3 Koba comes back because the result was not good" do
    returned = [{7, "claude", "done", []}, {12, "program", "returned", missing(7)}]
    assert next(returned, 7) == "opus"
    # The second try answered it.
    again = returned ++ [{7, "claude", "done", []}, {12, "program", "done", []}]
    assert next(again, 7) == "sonnet"

    review = [{11, "claude", "done", []}, {10, "claude", "changes_needed", []}]
    assert next(review, 11) == "opus"
    assert next([{10, "claude", "changes_needed", []}], 11) == "haiku"
    # The files changed, and the review was good.
    changed = [{10, "claude", "done", []}, {12, "program", "returned", missing(10, "review")}]
    assert next(changed, 10) == "haiku"

    version = [{16, "program", "handed_over", []}, {16, "claude", "done", []}]
    assert next(version, 16) == "haiku"
    assert next(version ++ [{16, "program", "handed_over", []}], 16) == "opus"
  end

  test "K50-AC3 a program that fails again after its correction" do
    first = [{9, "program", "failed", []}]
    assert next(first, 9, "fix") == "haiku"
    second = first ++ [{9, "fix", "done", []}, {9, "program", "failed", []}]
    assert next(second, 9, "fix") == "opus"
    passed = first ++ [{9, "fix", "done", []}, {9, "program", "done", []}]
    assert next(passed ++ [{9, "program", "failed", []}], 9, "fix") == "haiku"
  end

  test "K50-AC4 a sign-in, a stop, and a program that did not start keep the model" do
    assert next([{2, "claude", "stopped", []}], 2) == "haiku"
    # A note of the start is not a word of the agent.
    for events <- [[], [%{"event" => "failed"}]],
        do: assert(next([{2, "claude", "failed", [events: events]}], 2) == "haiku")

    # An earlier failure still counts after a stop.
    assert next([{2, "claude", "failed", []}, {2, "claude", "stopped", []}], 2) == "opus"
  end

  test "K50-AC5 Koba saves only the names and the steps that it knows" do
    assert :ok = Models.save(%{"2" => "haiku", "3" => "", "better" => "opus"}, true)
    assert %{models: %{"2" => "haiku", "better" => "opus"}, short_reviews: true} = Work.setting()
    # The place is another form.
    :ok = Work.save_setting(place: "rex")
    assert %{place: "rex", short_reviews: true, models: %{"2" => "haiku"}} = Work.setting()

    for wrong <- [%{"2" => "gpt"}, %{"2" => "--help"}, %{"13" => "haiku"}, %{"2" => ["haiku"]}],
        do: assert({:error, _} = Models.save(wrong, false))

    assert Work.setting().models == %{"2" => "haiku", "better" => "opus"}
    assert :ok = Models.save(%{"2" => ""}, false)
    assert %{models: models, short_reviews: false, place: "rex"} = Work.setting()
    assert models == %{}
  end

  defp run!(number, list) do
    now = DateTime.utc_now(:second)

    run =
      Repo.insert!(%Run{
        id: Ecto.UUID.generate(),
        repository: "example/repo",
        number: number,
        title: "Synthetic",
        place: "headless",
        mode: "steps",
        clone: "repo",
        folder: ".worktrees/GH-#{number}",
        branch: "feat/GH-#{number}",
        started_at: now,
        changed_at: now
      })

    Enum.reduce(list, [], fn {step, kind, state, more}, attempts ->
      fields = [state: state, finished_at: now] ++ more
      {:ok, attempt} = Attempts.start(run, attempts, step, kind, fields)
      attempts ++ [attempt]
    end)
  end

  test "K50-AC7 the report has a row for each step and model" do
    haiku = [asked_model: "haiku", model: "claude-haiku-4-5"]
    opus = [model: "claude-opus-4-8"]

    run!("1", [
      {2, "claude", "failed", haiku ++ [cost: 0.25, worked: 60]},
      {2, "claude", "done", opus ++ [cost: 1.0, worked: 120]},
      {7, "claude", "done", opus ++ [cost: 2.0, worked: 600]},
      {9, "program", "failed", [worked: 900]},
      {9, "fix", "done", haiku ++ [cost: 0.5, worked: 30]},
      {9, "program", "done", []},
      {10, "claude", "changes_needed", opus ++ [cost: 1.0]}
    ])

    [old] =
      run!("2", [{2, "claude", "done", [asked_model: "haiku", cost: 0.25, worked: 60]}])

    rows = Models.report()
    row = fn key, model -> Enum.find(rows, &(&1.key == key and &1.model == model)) end

    # No try has a record of its payment, so the number has no dollars, and the text says it (#168).
    assert %{
             runs: 1,
             tries: 1,
             failed: 1,
             corrected: 0,
             seconds: 60,
             cost: nil,
             use: "$0.25 at API prices, what pays: not known"
           } = row.("2", "claude-haiku-4-5")

    assert %{runs: 1, tries: 1, failed: 0, corrected: 0} = row.("2", "claude-opus-4-8")
    assert %{failed: 0, corrected: 1, seconds: 600} = row.("7", "claude-opus-4-8")
    assert %{name: "Correction of a program", corrected: 0} = row.("fix", "claude-haiku-4-5")
    assert %{tries: 1} = row.("2", "haiku")
    refute Enum.any?(rows, &(&1.key == "9"))
    assert Enum.map(rows, & &1.key) == ~w(2 2 2 7 10 fix)

    # A try from before this release has its model only in the index of the sessions.
    Repo.update!(Ecto.Changeset.change(old, asked_model: nil))
    assert Enum.any?(Models.report(), &(&1.key == "2" and &1.model == nil))
    Repo.insert!(%Koba.Sessions.Repository{repository: "example/repo"})

    Repo.insert!(%Koba.Sessions.Session{
      repository: "example/repo",
      session: old.id,
      model: "claude-opus-4-8"
    })

    assert %{runs: 2, tries: 2} =
             Enum.find(Models.report(), &(&1.key == "2" and &1.model == "claude-opus-4-8"))
  end
end
