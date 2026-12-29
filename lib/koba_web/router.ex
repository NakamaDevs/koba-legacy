defmodule KobaWeb.Router do
  use KobaWeb, :router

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

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", KobaWeb do
    pipe_through :browser

    live_session :default, on_mount: [KobaWeb.SignedIn, KobaWeb.WorkHook, KobaWeb.NoticeHook] do
      live "/", HomeLive
      live "/repositories", RepositoriesLive
      live "/map", MapLive
      live "/tasks", TasksLive
      live "/tasks/:id", TaskLive
      live "/repository-tasks", RepositoryTasksLive
      live "/tickets", TicketsLive
      live "/tickets/:owner/:name/:number", TicketLive
      live "/plan", PlanLive
      live "/agents", AgentsLive
      live "/steps", StepsLive
      live "/notifications", NoticesLive
      live "/notifications/:id", NoticeLive, :ticket
      live "/notifications/:id/rex", NoticeLive, :rex
      live "/models", ModelsLive
      live "/computers", ComputersLive
      live "/computers/:id", ComputerLive
    end
  end

  scope "/", KobaWeb do
    pipe_through :evidence
    get "/tickets/:owner/:name/:number/evidence/:run/:attempt/:index", EvidenceController, :show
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

  # See `docs/specs/k36-sign-in-to-the-server.md`. An address here can have a code, so no log has it.
  scope "/", KobaWeb do
    pipe_through [:server, :browser]

    get "/sign-in", SignInController, :new, log: false
    post "/sign-in", SignInController, :create, log: false
    get "/sign-in/callback", SignInController, :return, log: false
    post "/sign-out", SignInController, :delete, log: false

    live_session :server, on_mount: [KobaWeb.SignedIn, KobaWeb.WorkHook, KobaWeb.NoticeHook] do
      live "/sign-ins", SignInsLive
    end
  end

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
