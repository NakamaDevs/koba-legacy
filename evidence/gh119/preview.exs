# A local test site for the browser checks. Use a dedicated test database.
alias Koba.{Computers, Pulls, Workspace}
alias Koba.Computers.Connections
alias KobaWeb.Endpoint

nil = System.get_env("KOBA_SERVER")
for key <- ~w(GITHUB_TOKEN GH_TOKEN LINEAR_API_KEY KOBA_CONFIG_JSON KOBA_DATABASE_URL), do: System.delete_env(key)
port =
  case Mix.env() do
    :test ->
      "koba_test_gh119_browser" = Application.fetch_env!(:koba, Koba.Repo)[:database]
      4197
    :dev ->
      "1" = System.get_env("KOBA_PREVIEW")
      config = Application.fetch_env!(:koba, Koba.Repo)
      Application.put_env(:koba, Koba.Repo, config |> Keyword.delete(:url) |>
        Keyword.merge(database: "koba_test_gh119_tidewave", hostname: "127.0.0.1", port: 54392))
      4198
  end
Application.put_env(:koba, :start_jido, false)
Application.put_env(:koba, :preview_read_only, true)
Application.put_env(:koba, :notify, false)
Application.delete_env(:koba, :config_text)
root = Path.join(System.tmp_dir!(), "koba-preview-#{System.pid()}")
File.mkdir!(root)
Application.put_env(:koba, :workspace, root)
Application.put_env(:koba, :config_file, Path.join(root, "koba.json"))
Application.put_env(:koba, :work_environment, [{"HOME", root}])
Application.put_env(:koba, :rex, "/usr/bin/false")
Application.put_env(:koba, :session_prefix, "test-")
Application.put_env(:koba, Endpoint, Keyword.merge(Application.fetch_env!(:koba, Endpoint),
  server: true, url: [host: "localhost", port: port, scheme: "http"],
  check_origin: ["http://localhost:#{port}", "http://127.0.0.1:#{port}"],
  http: [ip: {127, 0, 0, 1}, port: port]))
{:ok, _} = Application.ensure_all_started(:koba)
if Mix.env() == :test, do: Ecto.Adapters.SQL.Sandbox.mode(Koba.Repo, :auto)
{:ok, _} = Supervisor.start_child(Koba.Supervisor, Koba.Jido)
{:ok, _} = Supervisor.start_child(Koba.Supervisor, Connections)
{:ok, _} = Supervisor.start_child(Koba.Supervisor, {Task.Supervisor, name: Koba.Work.Programs})

File.write!(Workspace.config_path(), Jason.encode!(%{
  "github_owners" => ["example"], "schema_version" => 1,
  "repositories" => [%{"repository" => "example/orbit", "path" => "orbit", "default_branch" => "trunk"}]
}))
:ok = Workspace.read_config()
repos = [{"orbit", "orbit"}, {"atlas", "atlas"}, {"experiments/atlas", "atlas"}, {"relay", "relay"}]
rows = for {path, name} <- repos do
  %{"path" => path, "parent" => nil, "repository" => "example/" <> name,
    "submodule" => false, "meta" => false, "commits" => %{}, "last_commit_at" => nil, "worktrees" => 0}
end
:ok = Workspace.observe(fn -> %{repositories: rows, tickets: %{}} end, fn -> {:ok, []} end)
now = DateTime.utc_now()
stories = [
  {"Restore the import after a lost connection", "Awaiting decision", 1},
  {"Keep the selected project after sign-in", "In review", 2},
  {"Verify the release on a clean machine", "Todo", 2},
  {"Compare two ways to cache reports", "Todo", 3},
  {"Keep older receipts for a second check", "Todo", 3}
]
issues = for {{title, status, priority}, n} <- Enum.with_index(stories, 41) do
  %Koba.Tickets.Issue{number: n, title: title, url: "https://example.test/issues/#{n}",
    board_status: status, priority: priority, assigned: :other, comments: [], created_at: DateTime.add(now, -7, :day),
    cycle: %{"source" => "status", "current" => true}, updated_at: now}
end
:ok = Koba.Observer.observe("example/orbit", fn _ -> {:ok, %{issues: issues, tags: []}} end)
titles = ["Keep filters across tabs", "Retry a failed import", "Add a report preview", "Check touch targets"]
drafts = for {title, n} <- Enum.with_index(titles, 11) do
  %{"draft" => true, "title" => title, "branch" => "fix/update-#{n}", "number" => n,
    "url" => "https://example.test/atlas/pull/#{n}", "closes" => [], "assignee" => "example",
    "checks" => if(n == 11, do: "FAILURE"),
    "updated_at" => DateTime.to_iso8601(DateTime.add(now, -45 + n * 2, :day))}
end
:ok = Pulls.observe(["example/atlas"], fn _, _ -> {:ok, drafts} end)

for {name, folders, online} <- [{"Laptop", ["work/orbit", "lab/atlas"], true},
                                  {"Build node", ["work/orbit", "work/relay"], false}] do
  id =
    case Enum.find(Computers.list(), &(&1.name == name)) do
      nil ->
        {:ok, code} = Computers.new_code(name, now)
        hash = code.text |> String.replace("-", "") |> Computers.hash()
        {:ok, id} = Computers.add(hash, Computers.hash(:crypto.strong_rand_bytes(32)), now)
        id
      computer -> computer.id
    end
  clones = for folder <- folders do
    %{"folder" => folder, "repository" => "example/" <> Path.basename(folder),
      "branch" => "main", "changes" => 0, "last_commit_at" => "none",
      "worktrees" => [], "worktrees_outside" => 0}
  end
  :ok = Computers.save_state(id, %{version: "0.31.1", rex: "works", clones: clones}, now)
  if online, do: :ok = Connections.enter(id)
end

Code.require_file("results.exs", __DIR__)
Code.require_file("destinations.exs", __DIR__)
if Mix.env() == :test, do: Code.require_file("faults.exs", __DIR__)
IO.puts("Synthetic preview ready on http://localhost:#{port}")
receive do
  :finish -> :ok
end
