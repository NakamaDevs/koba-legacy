import Config

# The Koba of the owner: a release on their own computer. See docs/specs/k51-fast-restart.md.
# It is not a server (K36), so it has no sign-in, and it listens on this computer only.
config :koba, Koba.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  port: 54391,
  # The SQL log would hold issue text.
  log: false,
  # The same database as `mise run server`, so the history stays.
  database: "koba_dev",
  pool_size: 10

config :koba, KobaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}],
  # As in development: `tailscale serve` gives another name, and `KobaWeb.Access` has the rules.
  check_origin: false,
  server: true,
  cache_static_manifest: "priv/static/cache_manifest.json"

config :koba, dev_routes: false
config :logger, level: :info
