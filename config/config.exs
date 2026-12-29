# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# The kind of this build. Only the one for production can be a server.
# See docs/specs/k36-sign-in-to-the-server.md.
config :koba, build: config_env()

# The folder that holds all repositories: the parent folder of this one.
config :koba, workspace: Path.expand("../..", __DIR__)

# The GitHub accounts whose repositories Koba reads. It does not write to them.
config :koba, owners: ["NakamaDevs", "hectorddmx"]

# Who can open the agent sessions: "local" for this computer only, or "person" to also permit a
# person that Tailscale names. Another value works as "local". See docs/specs/k26-sessions.md.
config :koba, transcript_access: "local"

# Folders that more than one worktree uses. Koba shows their size.
config :koba,
  shared_caches: [
    {"Dart packages", "~/.pub-cache"},
    {"Dart analysis", "~/.dartServer"},
    {"Gradle", "~/.gradle/caches"},
    {"CocoaPods", "~/Library/Caches/CocoaPods"},
    {"Xcode build output", "~/Library/Developer/Xcode/DerivedData"}
  ]

config :koba,
  ecto_repos: [Koba.Repo],
  generators: [timestamp_type: :utc_datetime]

# On a busy computer, a query can wait longer for a connection than the 50 ms of the default. This is not an
# error. See docs/specs/k46-stay-up-on-a-busy-computer.md.
config :koba, Koba.Repo, queue_target: 2_000, queue_interval: 5_000

# The API. See docs/specs/k29-use-koba-from-outside.md.
config :koba, ash_domains: [Koba.Api]

# Ash does not compile without this choice. The other checks of Koba also count code points.
config :ash, default_string_length_count: :codepoints

# The type that `ash_json_api` gives. The extension `json` stays the type of normal JSON.
config :mime,
  types: %{"application/vnd.api+json" => ["json"]},
  extensions: %{"json" => "application/json"}

# An agent without work stays longer than the 30 minutes between two reads, so that the owner can see it. A
# server has no page for it. See docs/specs/k45-see-what-jido-does.md.
config :koba, Koba.Jido,
  activation: [
    idle_residency_timeout: :timer.minutes(if(config_env() == :prod, do: 5, else: 60))
  ]

# Configure the endpoint
config :koba, KobaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: KobaWeb.ErrorHTML, json: KobaWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Koba.PubSub,
  live_view: [signing_salt: "qXGWqOWb"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  koba: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.5",
  koba: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
