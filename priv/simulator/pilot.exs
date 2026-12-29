# Starts the Koba of a local pilot. `scripts/pilot.sh` calls it, after the database is ready:
#
#   KOBA_SIMULATE=1 KOBA_PILOT=FOLDER PORT=4199 mix run --no-start priv/simulator/pilot.exs
#
# The outside world is `Koba.Simulator`, and the home folder, the workspace and the Git servers are in FOLDER.
# See docs/local.md.
alias Koba.Simulator.Pilot

root = System.get_env("KOBA_PILOT") || raise "KOBA_PILOT must name the folder of the pilot"
true = Koba.Outside.simulated?() || raise "Start the pilot with KOBA_SIMULATE=1"
nil = System.get_env("KOBA_SERVER")

# The pilot never uses the database or the home folder of the Koba that works.
database = Application.fetch_env!(:koba, Koba.Repo)[:url] || ""
true = database =~ ~r{/koba_pilot\w*\z} || raise "The pilot needs its own database: koba_pilot"
paths = Pilot.paths(Path.expand(root))
true = System.user_home!() == paths.home || raise "HOME must be #{paths.home}"

for key <- ~w(KOBA_CONFIG_JSON KOBA_WORKSPACE KOBA_CONFIG), do: System.delete_env(key)
Application.delete_env(:koba, :config_text)

paths = Pilot.prepare(root)
port = Application.fetch_env!(:koba, KobaWeb.Endpoint)[:http][:port]
File.write!(Path.join(paths.home, ".koba/simulator-url"), Koba.Outside.base() <> "\n")

Application.put_env(:koba, :workspace, paths.workspace)
Application.put_env(:koba, :config_file, paths.config)
Application.put_env(:koba, :simulator_remotes, paths.remotes)
Application.put_env(:koba, :work_environment, [{"HOME", paths.home}])
Application.put_env(:koba, :tidewave, false)

Application.put_env(
  :koba,
  KobaWeb.Endpoint,
  Keyword.merge(Application.fetch_env!(:koba, KobaWeb.Endpoint),
    server: true,
    url: [host: "127.0.0.1", port: port, scheme: "http"],
    check_origin: ["http://localhost:#{port}", "http://127.0.0.1:#{port}"],
    http: [ip: {127, 0, 0, 1}, port: port],
    code_reloader: false,
    watchers: []
  )
)

{:ok, _} = Application.ensure_all_started(:koba)

IO.puts("""

The pilot of Koba works on http://127.0.0.1:#{port}
The simulated outside world is on http://127.0.0.1:#{port}/simulator
Its files are in #{paths.root}
The key of its API is in #{Path.join(paths.home, ".koba/api-key")}
Stop it with Ctrl+C, two times. `mise run pilot:reset` removes its files and its database.
""")

receive do
  :finish -> :ok
end
