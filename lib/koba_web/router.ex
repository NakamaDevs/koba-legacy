defmodule KobaWeb.Router do
  use KobaWeb, :router

  import KobaWeb.StudioRoutes

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {KobaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug KobaWeb.Access
  end

  pipeline :evidence do
    plug :fetch_session
    plug :put_secure_browser_headers
    plug KobaWeb.Access
  end

  pipeline :transcripts do
    plug KobaWeb.TranscriptAccess
  end

  pipeline :server do
    plug KobaWeb.ServerOnly
  end

  pipeline :local do
    plug KobaWeb.LocalOnly
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", KobaWeb do
    pipe_through :browser

    live_session :default, on_mount: [KobaWeb.SignedIn, KobaWeb.WorkHook, KobaWeb.NoticeHook] do
      live "/", HomeLive
      live "/repositories", RepositoriesLive
      live "/map", MapLive
      live "/projects", ProjectsLive
      live "/dependencies", DependenciesLive
      live "/security", SecurityLive
      live "/day", DayLive
      live "/settings", SettingsLive
      live "/tasks", TasksLive
      live "/runs-review", RunsReviewLive
      live "/slow", SlowLive
      live "/tasks/:id", TaskLive
      live "/dependabot/:id", DependabotLive
      live "/boards/:owner/:name", BoardLive
      live "/repository-tasks", RepositoryTasksLive
      live "/triage", TriageLive
      live "/tickets", TicketsLive
      live "/tickets/:owner/:name/:number", TicketLive
      live "/plan", PlanLive
      live "/people", PeopleLive
      live "/outbox", OutboxLive
      live "/fields", FieldsLive
      live "/agents", AgentsLive
      live "/releases", ReleasesLive
      live "/steps", StepsLive
      live "/comparisons", SandboxLive
      live "/notifications", NoticesLive
      live "/notifications/:id", NoticeLive, :ticket
      live "/notifications/:id/rex", NoticeLive, :rex
      live "/models", ModelsLive
      live "/computers", ComputersLive
      live "/computers/:id", ComputerLive
      live "/simulator", SimulatorLive
      live "/memory", MemoryLive
      live "/accounts", AccountsLive
      live "/inbox", InboxLive
    end

    # The pages of a guest and of the own account. They show no agent and no notification (#57).
    live_session :account, on_mount: [KobaWeb.SignedIn] do
      live "/account", AccountLive
      live "/guest", GuestLive
    end
  end

  scope "/", KobaWeb do
    pipe_through :evidence
    get "/tickets/:owner/:name/:number/evidence/:run/:attempt/:index", EvidenceController, :show
    # The file of a demo video of a release (#41).
    get "/releases/demo/:id", DemoController, :show
  end

  # A group of its own, so that a link from another page makes a full request, and the plug checks it.
  scope "/", KobaWeb do
    pipe_through [:browser, :transcripts]

    live_session :transcripts,
      on_mount: [KobaWeb.SignedIn, KobaWeb.TranscriptAccess, KobaWeb.WorkHook, KobaWeb.NoticeHook] do
      live "/sessions", SessionsLive
      live "/sessions/:id", SessionLive
    end

    get "/sessions/:id/transcript", TranscriptController, :show
  end

  # A group of its own, for the same reason. See `docs/specs/k45-see-what-jido-does.md`.
  scope "/", KobaWeb do
    pipe_through [:local, :browser]

    live_session :jido, on_mount: [KobaWeb.SignedIn, KobaWeb.WorkHook, KobaWeb.NoticeHook] do
      live "/jido", JidoLive
    end
  end

  scope "/" do
    pipe_through [:local, :browser]
    studio()
  end

  # See `docs/specs/k36-sign-in-to-the-server.md`. An address here can have a code, so no log has it.
  scope "/", KobaWeb do
    pipe_through [:server, :browser]

    get "/sign-in", SignInController, :new, log: false
    post "/sign-in", SignInController, :create, log: false
    get "/sign-in/callback", SignInController, :return, log: false
    post "/sign-out", SignInController, :delete, log: false

    # The accounts: a passkey, GitHub, an invite, a recovery code, and the request for access (#57).
    post "/sign-in/passkey/start", AccountSignInController, :passkey_start, log: false
    post "/sign-in/passkey", AccountSignInController, :passkey, log: false
    post "/sign-in/github", AccountSignInController, :github, log: false
    get "/sign-in/github/callback", AccountSignInController, :github_return, log: false
    get "/sign-in/invite", AccountSignInController, :invite, log: false
    post "/sign-in/invite", AccountSignInController, :accept, log: false
    get "/sign-in/recovery", AccountSignInController, :recovery, log: false
    post "/sign-in/recovery", AccountSignInController, :recover, log: false
    get "/sign-in/access", AccountSignInController, :access, log: false
    post "/sign-in/access", AccountSignInController, :ask, log: false

    live_session :server, on_mount: [KobaWeb.SignedIn, KobaWeb.WorkHook, KobaWeb.NoticeHook] do
      live "/sign-ins", SignInsLive
    end
  end

  # The simulated outside world of a local pilot. Without KOBA_SIMULATE=1, each address answers 404.
  forward "/simulator/api", Koba.Simulator.Plug

  scope "/hooks", KobaWeb do
    pipe_through :api

    post "/agents/:id", AgentHookController, :news
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:koba, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: KobaWeb.Telemetry
    end
  end
end
