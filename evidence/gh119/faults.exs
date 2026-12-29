# An example workflow with three faults for ticket #44 of the test preview. Nothing outside this database changes.
# A check failed and passed after a correction. A worker stopped after its effect. One branch waits for a quota.
alias Koba.WorkflowFaultWorker, as: Worker
alias Koba.Workflow

true = Application.fetch_env!(:koba, :preview_read_only)
"koba_test_gh119_browser" = Koba.Repo.config()[:database]
wake = DateTime.utc_now(:second) |> DateTime.add(1, :day)

steps =
  for {id, needs} <- [{"Import", []}, {"Import report", ["Import"]}, {"Search", []}, {"Search report", ["Search"]},
                      {"Export", []}, {"Export report", ["Export"]}] do
    %{"id" => String.replace(id, " ", "-"), "kind" => "check", "repo" => "example/orbit",
      "needs" => Enum.map(needs, &String.replace(&1, " ", "-")), "criteria" => [String.replace(id, " ", "-")], "input" => "v1", "expect" => "v1"}
  end

plan = Map.merge(Workflow.demo("example/orbit", 44), %{"steps" => steps, "workers" => 4,
  "acceptance" => Map.new(steps, &{&1["id"], "Check " <> &1["id"] <> "."}), "done" => Enum.map(steps, & &1["id"])})

case Workflow.read("example/orbit", 44) do
  {:ok, _} -> IO.puts("The example faults of ticket 44 are saved.")
  _ ->
    {:ok, _} = Worker.start_link(%{"Import" => [{:failed, "Row 213 was saved twice."}, :passed],
      "Search" => [{:hold, wake}], "Export" => [:lost_after]})
    {:ok, _} = Workflow.run(plan, worker: Worker)
    fixed = Enum.map(steps, &if(&1["id"] == "Import", do: %{&1 | "input" => "v2", "expect" => "v2"}, else: &1))
    {:ok, result} = Workflow.run(%{plan | "steps" => fixed, "revision" => plan["revision"] + 1}, worker: Worker)
    state = Worker.state()
    # A second start of a step with a saved effect is an error.
    true = Enum.all?(state.effects, fn {_, count} -> count == 1 end)
    1 = Worker.calls("Export")
    for step <- result["steps"], do: IO.puts("#{step["id"]}: #{step["status"]}, try #{step["attempt"]}")
    Agent.stop(Worker)
end
