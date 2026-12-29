# Read the synthetic trial history in a fresh process.
if Mix.env() != :test or
     not String.starts_with?(System.get_env("KOBA_TEST_DATABASE") || "", "koba_test_") do
  raise "Use a dedicated Koba test database."
end

for app <- [:logger, :ecto_sql, :postgrex, :jido] do
  {:ok, _} = Application.ensure_all_started(app)
end

Logger.configure(level: :warning)
{:ok, _} = Koba.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Koba.Repo, :auto)
{:ok, _} = Koba.Jido.start_link()
scope = %{workspace: "synthetic-local", experiment: System.fetch_env!("KOBA_SMOKE_EXPERIMENT")}
{:ok, [_, %{"result" => good}]} = Koba.Sandbox.Trials.history(scope, "control")
{:ok, [_, %{"result" => bad}]} = Koba.Sandbox.Trials.history(scope, "candidate")
"passed" = good["status"]
"failed" = bad["status"]
5050 = good["actual"]
5051 = bad["actual"]

for {name, result} <- [{"control", good}, {"candidate", bad}] do
  IO.puts(
    "#{name}: #{result["status"]} #{result["actual"]}/#{result["expected"]}; cleanup #{result["cleanup"]}; #{result["scratch_id"]}"
  )
end

IO.puts("Fresh process: two saved events per trial.")
