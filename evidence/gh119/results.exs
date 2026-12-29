# Example results for the browser preview. This script never starts a job.
alias Koba.Repo
alias Koba.Work.{Attempt, Run}

database = Repo.config()[:database]
true = database in ~w(koba_test_gh119_tidewave koba_test_gh119_browser) or
  (Mix.env() == :test and String.starts_with?(database, "koba_test"))
54392 = Repo.config()[:port]
now = DateTime.utc_now(:second)
at = fn minutes -> DateTime.add(now, -minutes, :minute) end
sha = "6a1560cd2e679670297111282e8a156e74a9400b"
source = "https://github.com/NakamaDevs/koba/blob/" <> sha

runs = [
  {"f6b3457e-5845-4b29-851c-24bfdc01d56b", 110, [
    {3, "claude", "done", "Keep imports idempotent after a disconnect.",
     %{"criteria" => [%{"id" => "A1", "text" => "Write each row once."}]}, %{}},
    {7, "claude", "done", "Reproduced a duplicate on reconnect.",
     %{"evidence" => [%{"criterion" => "A1", "test" => "test/import_test.exs"}]}, %{}},
    {9, "program", "failed", "The replay wrote the same row twice.", %{},
     %{"programs" => [%{"program" => "mise run verify", "status" => 1}], "status" => 1}}
  ]},
  {"2798c32b-973c-41d1-b4c7-71084a547564", 50, [
    {9, "fix", "done", "Used the import ID to reject a replay.",
     %{"decisions" => [%{"text" => "Keep a receipt for the last row."}]}, %{}},
    {9, "program", "done", "The replay test passed after the correction.", %{},
     %{"status" => 0, "programs" => [%{"program" => "mise run verify", "status" => 0}]}},
    {10, "claude", "done", "Reviewed the change. No open findings.",
     %{"artifacts" => [%{"kind" => "report", "ref" => source <> "/CHANGELOG.md", "label" => "Example change report"}]}, %{}},
    {12, "program", "done", "Checked the correction before integration.", %{},
     %{"conditions" => [%{"name" => "review", "ok" => true}, %{"name" => "tests", "ok" => true}], "status" => 0}},
    {15, "owner", "done", "Checked the result on two screen sizes.", %{"artifacts" => [
      %{"kind" => "screenshot", "ref" => source <> "/evidence/k54/tickets-375.png", "label" => "Mobile example"},
      %{"kind" => "screenshot", "ref" => source <> "/evidence/k54/agents-1280.png", "label" => "Desktop example"}
    ]}, %{}},
    {19, "program", "returned", "No receipt confirms a test after deployment.", %{"artifacts" => [
      %{"kind" => "document", "ref" => source <> "/docs/specs/k54-queue-of-tickets.md", "label" => "Example acceptance criteria"},
      %{"kind" => "monitoring", "ref" => "https://github.com/NakamaDevs/koba/actions", "label" => "Example workflow monitor"}
    ]}, %{"missing" => [%{"name" => "acceptance", "text" => "Repeat the import on the target."}]}}
  ]}
]

{:ok, _} = Repo.transaction(fn ->
  for {id, start, steps} <- runs do
    end_time = at.(start - 4 * length(steps))
    run = %Run{id: id, repository: "example/orbit", number: "41",
      title: "Restore the import after a lost connection", place: "headless", mode: "steps", engine: "flow",
      clone: "orbit", folder: "sample", branch: "fix/41-import", step: elem(List.last(steps), 0),
      state: "stopped", started_at: at.(start), changed_at: end_time, finished_at: end_time}
    Repo.insert!(run, on_conflict: :nothing)
    for {{step, kind, state, summary, extra, proof}, n} <- Enum.with_index(steps, 1) do
      attempt = %Attempt{run_id: id, position: n, turn: n, attempt: Enum.count(Enum.take(steps, n), &(elem(&1, 0) == step)), step: step, kind: kind,
        started_at: at.(start - n * 4 + 3), finished_at: at.(start - n * 4),
        state: state, message: summary, handoff: Map.put(extra, "summary", summary), proof: proof}
      Repo.insert!(attempt, on_conflict: :nothing)
    end
    true = length(Koba.Work.Attempts.list(run)) == length(steps)
  end
end)

# Bind the real recording of `demo/record.cjs` to the passing check. The clone is only in the temporary
# workspace. The dates and the author are fixed, so the same files always give the same revision.
media = Application.get_env(:koba, :preview_media) || Path.join(__DIR__, "demo")
files = ~w(result.png demo.mp4)

if Enum.all?(files, &File.regular?(Path.join(media, &1))) do
  clone = Path.join(Application.fetch_env!(:koba, :workspace), "orbit")
  hidden = for {"GIT_" <> _ = name, _} <- System.get_env(), do: {name, nil}

  git = fn arguments ->
    identity = ~w(-c user.name=Example -c user.email=example@example.test -c commit.gpgsign=false
      -c core.hooksPath=/dev/null -c core.autocrlf=false -c init.defaultBranch=trunk
      -c init.defaultObjectFormat=sha1)

    {output, 0} =
      System.cmd("git", ["-C", clone | identity] ++ arguments,
        stderr_to_stdout: true,
        env:
          hidden ++
            [
              {"GIT_CEILING_DIRECTORIES", Path.dirname(clone)},
              {"GIT_CONFIG_GLOBAL", "/dev/null"},
              {"GIT_CONFIG_NOSYSTEM", "1"},
              {"GIT_AUTHOR_DATE", "2026-01-01T00:00:00Z"},
              {"GIT_COMMITTER_DATE", "2026-01-01T00:00:00Z"}
            ]
      )

    String.trim(output)
  end

  File.mkdir_p!(Path.join(clone, "evidence"))
  if !File.dir?(Path.join(clone, ".git")), do: git.(~w(init -q --template=))
  for file <- files, do: File.cp!(Path.join(media, file), Path.join([clone, "evidence", file]))
  git.(~w(add -f -- evidence/result.png evidence/demo.mp4))
  if git.(~w(diff --cached --name-only)) != "", do: git.(["commit", "-q", "-m", "Record the replay"])
  commit = git.(~w(rev-parse HEAD))

  # Only the fixed synthetic run can change. Each other field of the attempt stays.
  "2798c32b-973c-41d1-b4c7-71084a547564" = id = elem(List.last(runs), 0)
  run = Repo.get_by!(Run, id: id, repository: "example/orbit", number: "41", folder: "sample")

  [attempt] =
    for a <- Koba.Work.Attempts.list(run), a.step == 9, a.kind == "program", a.state == "done", do: a

  artifacts = [
    %{"kind" => "screenshot", "ref" => "evidence/result.png", "label" => "Passing replay"},
    %{"kind" => "demo", "ref" => "evidence/demo.mp4", "label" => "Failed check and passing retry"}
  ]

  Koba.Work.Attempts.update(attempt,
    handoff: Map.put(attempt.handoff || %{}, "artifacts", artifacts),
    proof: Map.put(attempt.proof || %{}, "commit", commit)
  )

  IO.puts("The passing check has a recording at #{commit}.")
else
  IO.puts("No recording. Run evidence/gh119/demo/record.cjs, then start the preview again.")
end

IO.puts("Two example runs with nine results are ready.")
