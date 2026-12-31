defmodule Koba.ProfilesTest do
  use Koba.DataCase, async: false

  import Koba.ApiFixture, only: [run!: 3]
  alias Koba.{Work, Workspace}
  alias Koba.Work.{Attempts, Profiles, Runner}

  @profile %{
    "id" => "review",
    "adapter" => "claude-code",
    "account" => "default",
    "node" => "local",
    "models" => ["haiku"],
    "actions" => ["claude", "fix", "inspect"],
    "reserve" => "25",
    "resume" => "same"
  }
  @policy %{"ids" => ["review"], "budget" => "50"}
  @request %{repository: "example/repo", number: "12", node: "local", kind: "claude", step: 2}

  setup do
    root = Koba.AgentFixture.agents!()
    %{root: root}
  end

  defp evidence(fields \\ []) do
    now = DateTime.utc_now(:second)

    fields =
      Keyword.merge(
        [asked_model: "haiku", model: "claude-haiku-4-5", finished_at: DateTime.add(now, -60)],
        fields
      )

    run!(1, [mode: "steps", finished_at: now], [{2, "claude", "done", fields}])
  end

  defp configure do
    assert :ok = Profiles.save(@profile)
    assert :ok = Profiles.policy("", @policy)
  end

  test "K70 first profile needs current evidence and does not replace existing settings" do
    assert {:error, _} = Profiles.setup_local("example/repo", "haiku", "100")
    evidence()
    assert {:error, _} = Profiles.setup_local("example/other", "haiku", "100")
    assert {:error, _} = Profiles.setup_local("example/repo", "haiku", "24")
    assert Profiles.list() == []
    assert Profiles.settings().policies == %{}
    assert :ok = Profiles.setup_local("example/repo", "haiku", "100")
    assert {:error, _} = Profiles.setup_local("example/repo", "haiku", "200")
    assert %{choice: %{model: "haiku", reserve: 25}, budget: 100} = Profiles.preview(@request)
  end

  test "K70 skip an unverified default model but respect an explicit K50 choice" do
    evidence()
    assert :ok = Profiles.save(%{@profile | "models" => ["opus", "haiku"]})
    assert :ok = Profiles.policy("", @policy)
    assert %{choice: %{model: "haiku"}} = Profiles.preview(@request)
    assert :ok = Koba.Work.Models.save(%{"2" => "opus"}, false)
    assert %{choice: nil, rows: [%{model: "opus", status: :unknown}]} = Profiles.preview(@request)
  end

  test "K70 a changed clone or a second repository cancels the first local save", %{root: root} do
    evidence()
    assert %{models: ["haiku"]} = Profiles.local_offer(Profiles.settings(), "example/repo")
    File.rename!(Path.join(root, "workspace/repo"), Path.join(root, "workspace/old"))
    assert {:error, _} = Profiles.setup_local("example/repo", "haiku", "100")
    File.rename!(Path.join(root, "workspace/old"), Path.join(root, "workspace/repo"))

    config = %{
      "schema_version" => 1,
      "repositories" => [
        %{"repository" => "example/repo", "path" => "repo"},
        %{"repository" => "example/other", "path" => "other"}
      ]
    }

    file = Path.join(root, "koba.json")
    File.write!(file, Jason.encode!(config))
    assert :ok = Workspace.read_config(file)
    assert {:error, _} = Profiles.setup_local("example/repo", "haiku", "100")
    assert Profiles.settings().policies == %{}
  end

  test "K70 the first local save checks evidence again after an account error" do
    evidence()
    assert %{models: ["haiku"]} = Profiles.local_offer(Profiles.settings(), "example/repo")
    now = DateTime.utc_now(:second)
    event = %{"event" => "result", "error" => "authentication_failed"}

    run!(2, [finished_at: now], [
      {2, "claude", "failed", [asked_model: "haiku", events: [event], finished_at: now]}
    ])

    assert {:error, _} = Profiles.setup_local("example/repo", "haiku", "100")
    assert Profiles.list() == []
  end

  test "K70-AC1 reject unknown fields, commands and duplicate IDs", %{root: root} do
    for changes <- [
          %{"token" => "synthetic"},
          %{"adapter" => "sh"},
          %{"account" => "sk-synthetic"},
          %{"actions" => ["push"]},
          %{"models" => ["--help"]},
          %{"reserve" => "0"},
          %{"resume" => "any"},
          %{"node" => "unknown"},
          %{"id" => "another profile"}
        ] do
      assert {:error, _} = Profiles.save(Map.merge(@profile, changes))
    end

    assert :ok = Profiles.save(@profile)
    assert {:error, _} = Profiles.save(@profile)
    assert [%{"id" => "review"}] = Profiles.list()
    Application.put_env(:koba, :workspace, Path.join(root, "different"))
    assert [] = Profiles.list()
  end

  test "K70-AC2 a recent model result is evidence on the same node only" do
    configure()
    assert %{choice: nil, rows: [%{status: :unknown}]} = Profiles.preview(@request)
    evidence(finished_at: DateTime.add(DateTime.utc_now(:second), -86_401))
    assert %{choice: nil} = Profiles.preview(@request)
    evidence()

    assert %{choice: %{id: "review", model: "haiku"}, rows: [%{status: :cli}]} =
             Profiles.preview(@request)

    assert %{choice: nil} = Profiles.preview(%{@request | node: "rex:other"})
    assert :ok = Profiles.update("review", %{@profile | "account" => "work"})
    assert %{choice: nil, rows: [%{status: :unknown}]} = Profiles.preview(@request)
  end

  test "K70-AC2 a sign-in error overrides prior success and editor handoff cannot dispatch" do
    configure()
    evidence()
    now = DateTime.utc_now(:second)
    event = %{"event" => "result", "error" => "authentication_failed"}

    run!(2, [finished_at: now], [
      {2, "claude", "failed", [asked_model: "haiku", events: [event], finished_at: now]}
    ])

    assert %{choice: nil, rows: [%{status: :missing_access}]} = Profiles.preview(@request)
    manual = %{@profile | "id" => "editor", "adapter" => "cursor", "models" => ["default"]}
    assert :ok = Profiles.save(manual)
    assert :ok = Profiles.policy("", %{@policy | "ids" => ["review", "editor"]})

    assert %{choice: nil, rows: [%{status: :missing_access}, %{status: :manual}]} =
             Profiles.preview(@request)

    assert %{choice: %{id: "editor"}} = Profiles.preview(%{@request | kind: "inspect"})
  end

  test "K70-AC3 repository policy restricts workspace choices and budget" do
    configure()
    evidence()
    extra = %{@profile | "id" => "other"}
    assert :ok = Profiles.save(extra)
    assert {:error, _} = Profiles.policy("example/repo", %{@policy | "ids" => ["other"]})
    assert {:error, _} = Profiles.policy("example/repo", %{@policy | "budget" => "51"})
    assert :ok = Profiles.policy("example/repo", %{@policy | "budget" => "20"})

    assert %{choice: nil, budget: 20, used: 0, rows: [%{reasons: [_ | _]}, %{reasons: [_ | _]}]} =
             Profiles.preview(@request)

    assert :ok = Profiles.policy("example/repo", @policy)
    assert %{choice: %{id: "review"}, budget: 50, used: 0} = Profiles.preview(@request)
    assert %{choice: nil} = Profiles.preview(%{@request | repository: "unknown/repo"})
    assert %{used: 0} = Profiles.preview(@request)
  end

  test "K70-AC4 admission reserves the ticket budget once and rejects a second try" do
    configure()
    evidence()
    assert :ok = Profiles.policy("", %{@policy | "budget" => "25"})
    first = run!(12, [mode: "steps"], [])
    assert {:ok, attempt} = Profiles.start(first, [], 2, "claude", [])
    assert attempt.asked_model == "haiku"
    assert {:error, :exists} = Profiles.start(first, [], 2, "claude", [])
    assert [^attempt] = Attempts.list(first)
    assert %{used: 25, choice: nil} = Profiles.preview(@request)

    attempt =
      Attempts.update(attempt, state: "done", finished_at: DateTime.utc_now(:second), cost: 0.019)

    assert %{used: 2} = Profiles.preview(@request)
    assert {:error, {:profile, _}} = Profiles.start(first, [attempt], 3, "claude", [])
    assert [^attempt] = Attempts.list(first)
  end

  test "K70-AC4 two claims for the same task cannot reserve more than the budget" do
    configure()
    evidence()
    assert :ok = Profiles.policy("", %{@policy | "budget" => "25"})
    runs = List.duplicate(run!(12, [mode: "steps"], []), 2)
    claims = Task.async_stream(runs, &Profiles.start(&1, [], 2, "claude", []), timeout: 30_000)
    results = Enum.map(claims, fn {:ok, result} -> result end)
    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &match?({:error, :exists}, &1)) == 1
    assert %{used: 25} = Profiles.preview(@request)
  end

  test "K70-AC5 a profile change blocks a resume and never adds a reservation" do
    configure()
    evidence()
    run = run!(12, [mode: "steps"], [])
    assert {:ok, attempt} = Profiles.start(run, [], 2, "claude", [])
    assert :ok = Profiles.check(run, attempt, "resume")
    assert :ok = Profiles.update("review", %{@profile | "resume" => "never"})
    assert {:error, _} = Profiles.check(run, attempt, "resume")
    assert :ok = Profiles.update("review", %{@profile | "account" => "work"})
    assert {:error, _} = Profiles.check(run, attempt, "start")
    assert %{used: 25} = Profiles.preview(@request)
  end

  test "K70-AC4 count older charges and block unreserved work on the same ticket" do
    configure()
    evidence()
    now = DateTime.utc_now(:second)

    run!(12, [mode: "steps", finished_at: now], [
      {2, "claude", "done", [finished_at: now, cost: 0.07]}
    ])

    assert %{used: 7, choice: %{id: "review"}} = Profiles.preview(@request)
    run = run!(12, [mode: "steps"], [{2, "claude", "working", [asked_model: "haiku"]}])
    [attempt] = Attempts.list(run)
    assert %{choice: nil, rows: [%{reasons: [_ | _]}]} = Profiles.preview(@request)
    assert {:error, _} = Profiles.check(run, attempt, "resume")
  end

  test "K70-AC3 the preview uses the retry model from the latest run" do
    configure()
    evidence()
    :ok = Work.Models.save(%{"2" => "haiku", "better" => "opus"}, false)
    now = DateTime.utc_now(:second)

    run!(12, [mode: "steps", finished_at: now], [
      {2, "claude", "failed", [finished_at: now, events: [%{"event" => "result"}]]}
    ])

    assert %{choice: nil, rows: [%{model: "opus"}]} = Profiles.preview(@request)
  end

  test "K70-AC5 a changed budget or a disabled policy blocks the same open attempt" do
    configure()
    evidence()
    run = run!(12, [mode: "steps"], [])
    assert {:ok, attempt} = Profiles.start(run, [], 2, "claude", [])
    assert :ok = Profiles.policy("", %{@policy | "budget" => "25"})
    assert :ok = Profiles.check(run, attempt, "resume")
    attempt = Attempts.update(attempt, cost: 0.26)
    assert {:error, _} = Profiles.check(run, attempt, "resume")
    assert :ok = Profiles.disable("")
    assert {:error, _} = Profiles.check(run, attempt, "start")
  end

  test "K70-AC4 the runner stops before dispatch and leaves no model attempt" do
    configure()
    run = run!(12, [mode: "steps"], [])
    Runner.take_turn(run, step: 2)
    assert %{state: "failed", message: message} = Work.get(run.id)
    assert message =~ "profile"
    assert [] == Attempts.list(run)
    assert %{used: 0} = Profiles.preview(@request)
  end

  test "the check before a start looks for the program in the search path of the step", %{
    root: root
  } do
    run = %{server: nil, place: "headless"}
    attempt = %{kind: "claude", adapter: "claude-code", step: 7}
    # The search path of the step has the program `claude` of this test.
    assert :ok = Profiles.ready(run, attempt, "prompt")

    # A search path without it. The search path of Koba itself does not count.
    empty = Path.join(root, "empty")
    File.mkdir_p!(empty)
    Application.put_env(:koba, :work_environment, [{"PATH", empty}])

    assert {:error, "The program claude is not installed on this computer. Step 7 needs it."} =
             Profiles.ready(run, attempt, "prompt")
  end

  test "K70-AC6 no workspace policy keeps the model from K50" do
    assert :ok = Profiles.save(@profile)
    run = run!(12, [mode: "steps"], [])
    assert {:ok, attempt} = Profiles.start(run, [], 2, "claude", asked_model: "sonnet")
    assert attempt.asked_model == "sonnet"
    assert :ok = Profiles.check(run, attempt, "start")
    assert %{used: 0, active: false} = Profiles.preview(@request)
    assert Workspace.config_error() == nil
  end
end
