import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/koba start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :koba, KobaWeb.Endpoint, server: true
end

# The agents of a test must not call the Koba that works on this computer.
if config_env() != :test do
  config :koba, KobaWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4150"))]
end

# Local settings, for example from mise.local.toml, which Git ignores. The tests do
# not read them.
if config_env() != :test do
  if workspace = System.get_env("KOBA_WORKSPACE") do
    config :koba, workspace: Path.expand(workspace)
  end

  if file = System.get_env("KOBA_CONFIG") do
    config :koba, config_file: Path.expand(file)
  end

  # The text of this file, for a server without a folder for it. An empty text is a missing one.
  text = System.get_env("KOBA_CONFIG_JSON", "")
  if String.trim(text) != "", do: config(:koba, config_text: text)

  if prefix = System.get_env("KOBA_SESSION_PREFIX") do
    config :koba, session_prefix: prefix
  end

  if access = System.get_env("KOBA_TRANSCRIPT_ACCESS") do
    config :koba, transcript_access: access
  end

  if System.get_env("KOBA_NOTIFICATIONS") in ~w(off false no 0) do
    config :koba, notify: false
  end

  # New runs with steps go on when Koba stops. See docs/specs/k48-durable-steps.md.
  if System.get_env("KOBA_DURABLE_STEPS") in ~w(on true yes 1) do
    config :koba, durable_steps: true
  end

  # The account of `gh` for Koba, whatever account is active. See docs/specs/k230-one-github-account.md.
  account = String.trim(System.get_env("KOBA_GITHUB_ACCOUNT", ""))
  if account != "", do: config(:koba, github_account: account)

  if owners = System.get_env("KOBA_OWNERS") do
    config :koba, owners: String.split(owners, ",", trim: true)
  end
end

# A local pilot: GitHub, Linear, Oshaberi, OSV, and the programs of the agents are simulators on this computer,
# and Koba refuses each real one. See `Koba.Outside` and docs/local.md.
if config_env() in [:dev, :local] and System.get_env("KOBA_SIMULATE") in ~w(on true yes 1) do
  config :koba, simulate: true
end

# See docs/specs/k51-fast-restart.md. scripts/local.pl gives these values.
if config_env() == :local do
  config :koba, KobaWeb.Endpoint, secret_key_base: System.fetch_env!("SECRET_KEY_BASE")
end

# Another database, for example for a development copy next to the Koba that works.
if config_env() in [:dev, :local] do
  if url = System.get_env("KOBA_DATABASE_URL") do
    config :koba, Koba.Repo, url: url
  end
end

if config_env() == :dev do
  config :koba, :tidewave, System.get_env("KOBA_TIDEWAVE") == "1"

  # The file watcher gives full paths.
  here = Regex.escape(File.cwd!())

  # Reload browser tabs when matching files change.
  config :koba, KobaWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      # Only the files of this checkout: an agent changes files in .worktrees.
      patterns: [
        # Static assets, except user uploads
        ~r"^#{here}/priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"^#{here}/lib/koba_web/router\.ex$"E,
        ~r"^#{here}/lib/koba_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

# The clients of the tests are on this computer, and a test of the private site has its own list.
if config_env() == :test, do: config(:koba, private_site_peers: [{127, 0, 0, 1}])

# The exact addresses that can connect to the server, usually only its proxy. An empty list refuses all of
# them. `koba eval` for the migrations is no server. See docs/specs/k81-private-site.md.
if config_env() == :prod and System.get_env("KOBA_SERVER") == "true" do
  text = System.get_env("KOBA_PRIVATE_SITE_PEERS", "")
  parts = if String.trim(text) == "", do: [], else: String.split(text, ",")

  peers =
    for part <- parts do
      part = String.trim(part)

      # Erlang also reads forms such as 0xac.20.0.2, so an IPv4 address must be the same after the read.
      with true <- part =~ ~r/\A[0-9a-fA-F:.]+\z/,
           {:ok, address} <- :inet.parse_strict_address(String.to_charlist(part)),
           true <- tuple_size(address) == 8 or to_string(:inet.ntoa(address)) == part,
           # An IPv4 address in the form of IPv6 is the IPv4 address.
           address =
             (case address do
                {0, 0, 0, 0, 0, 0xFFFF, _, _} -> :inet.ipv4_mapped_ipv6_address(address)
                _ -> address
              end),
           # No open address, group of computers, or broadcast.
           false <- address == {0, 0, 0, 0, 0, 0, 0, 0},
           false <-
             tuple_size(address) == 4 and (elem(address, 0) == 0 or elem(address, 0) >= 224),
           false <- tuple_size(address) == 8 and elem(address, 0) >= 0xFF00 do
        address
      else
        _ ->
          raise "KOBA_PRIVATE_SITE_PEERS is wrong. It needs exact IP addresses, with a comma between them. " <>
                  "A range, a name, a port, and an address for all computers are not possible."
      end
    end

  config :koba, private_site_peers: Enum.uniq(peers)
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :koba, Koba.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  # Koba.ServerMode checks this name before the server starts. A command such as `mix ecto.migrate` works
  # without it. A browser writes its `Origin` with small letters, and Phoenix compares each letter.
  host = String.downcase(System.get_env("PHX_HOST") || "")

  config :koba, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :koba, KobaWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    check_origin: ["https://#{host}"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :koba, KobaWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :koba, KobaWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
