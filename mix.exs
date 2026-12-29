defmodule Koba.MixProject do
  use Mix.Project

  def project do
    [
      app: :koba,
      version: "0.32.4",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      # When the application ends, the whole process ends, and something can start it again.
      start_permanent: Mix.env() != :test,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Koba.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:jido, "== 3.0.0-beta.3"},
      # A page about the agents, only on your computer. Read the code of a new commit before you use it.
      # See docs/specs/k45-see-what-jido-does.md.
      {:jido_studio,
       github: "agentjido/jido_studio",
       ref: "63e2effd11ca226f0e01eddfcb90d909efab6d01",
       only: [:dev, :test, :local]},
      # The API is a small layer of Ash above the functions of Koba. See docs/specs/k29-use-koba-from-outside.md.
      {:ash, "== 3.43.0"},
      {:ash_json_api, "== 1.9.0"},
      # Only its MCP server and its tools. See docs/specs/k33-use-koba-through-mcp.md.
      {:ash_ai, "== 1.5.6"},
      {:phoenix, "~> 1.8.13"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:tidewave, "~> 0.9.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:salad_ui, "== 1.0.0"},
      {:lucide,
       github: "lucide-icons/lucide",
       tag: "1.96.0",
       sparse: "icons",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:mdex, "== 0.15.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      # The connection of a connector to its server. `req_llm` has the same package.
      # See docs/specs/k34-many-computers.md.
      {:websockex, "== 0.5.2"},
      # The sign-in to a server. See docs/specs/k36-sign-in-to-the-server.md.
      {:assent, "== 0.4.0"},
      # The checks of a passkey (WebAuthn), so that Koba writes no cryptography. See #57.
      {:wax_, "== 0.7.2"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": [
        &get_tailwind/1,
        "tailwind.install --if-missing",
        "esbuild.install --if-missing"
      ],
      "assets.build": ["compile", "tailwind koba", "esbuild koba"],
      "assets.deploy": [
        "tailwind koba --minify",
        "esbuild koba --minify",
        "phx.digest"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end

  # Tailwind 0.5.2 accepts 2 certificates between the one of the host and the root, and github.com sends 3. Req
  # accepts them, with the same checks. Version 0.5.3 corrects it. Remove this function when that version is 7 days
  # old, on 2027-01-04. The task tailwind.install does nothing when the file is here.
  defp get_tailwind(_args) do
    Mix.Task.run("loadpaths")
    version = Tailwind.configured_version()

    if Tailwind.bin_version() != {:ok, version} do
      {:ok, _} = Application.ensure_all_started(:req)
      release = "https://github.com/tailwindlabs/tailwindcss/releases/download/v#{version}/"
      name = "tailwindcss-#{Tailwind.configured_target()}"
      sums = Req.get!(release <> "sha256sums.txt", decode_body: false, redirect_log_level: false)
      file = Req.get!(release <> name, decode_body: false, redirect_log_level: false)
      sum = Base.encode16(:crypto.hash(:sha256, file.body), case: :lower)

      if {sums.status, file.status} != {200, 200} or
           "#{sum}  ./#{name}" not in String.split(sums.body, "\n") do
        Mix.raise("The download of #{name} #{version} failed, or its checksum is wrong.")
      end

      path = Tailwind.bin_path()
      File.mkdir_p!(Path.dirname(path))
      # macOS needs a new file for a new program.
      File.rm(path)
      File.write!(path, file.body)
      File.chmod!(path, 0o755)
    end
  end
end
