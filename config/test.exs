import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
# KOBA_TEST_DATABASE names the database of one run. See scripts/test_run.pl.
config :koba, Koba.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  # The server of the tests in `compose.yaml`. The Koba that works has another one.
  port: 54392,
  database:
    System.get_env("KOBA_TEST_DATABASE") ||
      "koba_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  # A complete `mise run verify` has three pools. The size does not grow with the cores, so several
  # worktrees can run at the same time.
  pool_size: 8,
  # The processes of one test share a connection. On a busy computer, one of them can wait for it
  # longer than the 50 ms of the default, and this is not an error.
  queue_target: 5_000,
  queue_interval: 10_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :koba, KobaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "XaFFS6w+WBkfhxVo8aBa+KIvVe/McVrSwI75wwNmGBeEMtDgocRbHSxfE88ebZLR",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :koba, start_jido: false

# A test shows no notification on the computer of the owner.
config :koba, notify: false

# A page in a test shows each change at once.
config :koba, :page_pause, 0

# A new agent that says nothing asks something at once.
config :koba, :work_quiet, 0

# Koba looks often at the session of a model: for its answer, and if it is still open.
config :koba, :model_look, {20, 100}

# The task of a board never asks the real GitHub in a test, and it does not wait between two changes.
config :koba, upkeep_closed: true, upkeep_pause: 0

# KOBA_TEST_DURABLE=1 runs the tests of the runner with durable steps. See docs/specs/k48-durable-steps.md.
config :koba, durable_steps: System.get_env("KOBA_TEST_DURABLE") == "1"

# A test writes nothing to a tracker, and the outbox sends nothing by itself.
config :koba, tracker_writes: false, outbox_sender: false, people_notice: false

# The agents of the tests write no walkthrough, so a step without one does not fail. See `Koba.Walkthrough.Step`.
config :koba, walkthrough_needed: false

# A busy computer must not change what the tests see.
config :koba, :work_measure, %{load: 0.0, processor: 0}

# No test starts a virtual machine. A test of the engine gives its own function. See `Koba.Sandbox.Tart`.
config :koba, tart_installed: false, smolvm_installed: false

# No test looks at the free memory or the free disk of the computer before it makes a machine.
config :koba, :machine_free, %{}

# The interface Mado asks no model in a test. A test gives its own function. See `Koba.Mado.Choose`.
config :koba, :mado_model, false
