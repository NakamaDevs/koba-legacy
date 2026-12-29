# Example release records for ticket #42 of the browser preview. This script never contacts a destination.
# Version 1.0.0 works on the server. Version 2.0.0 failed there, and its store package is in review.
alias Koba.Repo
alias Koba.Work.{Attempt, Run}

true = Application.fetch_env!(:koba, :preview_read_only)
true = Repo.config()[:database] in ~w(koba_test_gh119_tidewave koba_test_gh119_browser)
54392 = Repo.config()[:port]
now = DateTime.utc_now(:second)

policy = fn version, letter ->
  %{"repository" => "example/orbit", "number" => "42", "version" => version,
    "revision" => String.duplicate(letter, 40), "checks" => ["verify"],
    "destinations" => for {id, kind} <- [{"Server", "server"}, {"Store", "store"}] do
      %{"id" => id, "kind" => kind, "required" => true, "signature" => false}
    end}
end

receipt = fn policy, id, stage, proof ->
  letter = String.first(policy["revision"])
  Map.merge(Map.take(policy, ~w(repository number revision version)), %{
    "id" => "#{id}-#{policy["version"]}-#{stage}", "destination" => id, "stage" => stage,
    "attempt" => 1, "digest" => String.duplicate(letter, 64), "proof" => proof})
end

{first, next} = {policy.("1.0.0", "a"), policy.("2.0.0", "b")}

programs = [
  {"0d6a7c58-8c0e-4c43-9a35-1f0b6b0f7a11", 300, "done", "Version 1.0.0 opens the selected project.", first, [
    receipt.(first, "Server", "available", %{"checks" => %{"verify" => "passed"},
      "changelog" => "docs/changes.md", "demo" => "evidence/demo.mp4"}),
    receipt.(first, "Server", "accepted", %{"running_digest" => String.duplicate("a", 64),
      "visible_test" => %{"name" => "Open the selected project", "outcome" => "passed"}})]},
  {"9c1d2e3f-4a5b-4c6d-8e7f-3a2b1c0d9e33", 60, "done", "The store has the package of version 2.0.0.", next, [
    receipt.(next, "Store", "submitted", %{}),
    receipt.(next, "Store", "in_review", %{})]},
  {"5b0f7f0e-2f55-4b0a-8f0a-6b1f6f1f2c22", 40, "failed", "Version 2.0.0 did not start on the server.", next, [
    receipt.(next, "Server", "failed", %{"reason" => "The server did not start."})]}
]

{:ok, _} = Repo.transaction(fn ->
  for {id, start, state, summary, policy, receipts} <- programs, is_nil(Repo.get(Run, id)) do
    [begun, ended] = for minutes <- [start, start - 5], do: DateTime.add(now, -minutes, :minute)
    Repo.insert!(%Run{id: id, repository: "example/orbit", number: "42",
      title: "Keep the selected project after sign-in", place: "headless", mode: "steps", engine: "flow",
      clone: "orbit", folder: "sample", branch: "fix/42-project", step: 17, state: "stopped",
      started_at: begun, changed_at: ended, finished_at: ended})
    Repo.insert!(%Attempt{run_id: id, position: 1, turn: 1, attempt: 1, step: 17, kind: "program",
      state: state, message: summary, started_at: begun, finished_at: ended,
      handoff: %{"summary" => summary},
      proof: %{"commit" => policy["revision"], "status" => if(state == "done", do: 0, else: 1),
        "delivery_policy" => policy, "delivery_receipts" => receipts}})
  end
end)
IO.puts("Example release records are ready for ticket 42.")
