defmodule PepeWeb.Router do
  use PepeWeb, :router

  import Phoenix.LiveView.Router

  pipeline :api do
    plug :accepts, ["json"]
  end

  # The /v1 API adds bearer-token auth: open when no tokens exist, scoped once they do.
  pipeline :v1_api do
    plug :accepts, ["json"]
    plug PepeWeb.ApiAuth
  end

  # Reading the billing record is a permission of its own, not something every valid token
  # carries - see PepeWeb.UsageAuth, which is also where the reach of the one doing the
  # reading is resolved.
  pipeline :usage_api do
    plug PepeWeb.UsageAuth
  end

  # A plugin's own HTTP route (Pepe.PluginRoute) - format is whatever that plugin's
  # protocol needs (an OAuth callback redirect is a browser GET, a custom RPC endpoint
  # might be JSON POST), so nothing is assumed here beyond "accept anything".
  pipeline :plugin_route do
    plug :accepts, ["*/*"]
  end

  pipeline :browser do
    plug :accepts, ["html"]
    # Fail-closed: without a dashboard password, only genuine loopback clients get in.
    plug PepeWeb.NetworkGuard
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PepeWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  # PepeWeb.Auth's dashboard-password gate, for an ordinary controller route (a LiveView
  # gates itself with the same module's on_mount instead - see live_session :dashboard below).
  pipeline :dashboard_auth do
    plug PepeWeb.Auth
  end

  scope "/", PepeWeb do
    pipe_through :api

    get "/health", HealthController, :index
    get "/healthz", HealthController, :index
  end

  # Inbound webhook channels (WhatsApp, ...). One route, dispatched by provider.
  # GET = verification handshake; POST = an inbound event. No CSRF (external caller).
  scope "/webhooks", PepeWeb do
    pipe_through :api

    get "/:project/:provider/:slug", WebhookController, :verify
    post "/:project/:provider/:slug", WebhookController, :receive
  end

  # A generic, provider-agnostic endpoint for crediting a project's prepaid balance -
  # see PepeWeb.BalanceWebhookController. Separate from the channel-provider webhooks
  # above (no agent, no session, no chat reply - just verify + credit + respond).
  scope "/webhooks/balance", PepeWeb do
    pipe_through :api

    post "/:project", BalanceWebhookController, :credit
  end

  # The chat widget's dashboard-managed appearance - must come before the generic
  # asset route below, or "config" would be looked up as a static file and 404.
  scope "/plugin-assets/pepe-widget", PepeWeb do
    pipe_through :api

    get "/config", WidgetConfigController, :show
  end

  # Static assets a plugin package declares (e.g. the built-in chat widget's JS/CSS).
  # One route for every package, resolved at request time - see Pepe.Plugins.asset_path/2.
  scope "/plugin-assets", PepeWeb do
    pipe_through :api

    get "/:plugin/*path", AssetController, :show
  end

  # A plugin's own arbitrary HTTP route (Pepe.PluginRoute) - one route for every enabled
  # plugin, resolved at request time. Every method funnels through :dispatch; the plugin
  # decides what it answers to.
  scope "/plugin-routes", PepeWeb do
    pipe_through :plugin_route

    match :*, "/:plugin/*path", PluginRouteController, :dispatch
  end

  # The web dashboard. Each section is a clean path; a specific conversation adds
  # `?chat=<key>` (session keys carry ":", so they ride in the query). The section is
  # carried by the live_action.
  scope "/", PepeWeb do
    pipe_through :browser

    # Dashboard sign-in (only enforced when a dashboard password is configured).
    get "/login", LoginController, :new
    post "/login", LoginController, :create
    delete "/logout", LoginController, :delete
  end

  scope "/", PepeWeb do
    pipe_through [:browser, :dashboard_auth]

    get "/dashboard/files/:token", DashboardFileController, :show

    # Two on_mount hooks: apply the configured locale, and gate on the dashboard
    # password (a no-op when none is set).
    live_session :dashboard,
      on_mount: [{PepeWeb.LiveLocale, :default}, {PepeWeb.Auth, :ensure}] do
      live "/", OverviewLive
      live "/overview", OverviewLive
      live "/chat", ChatLive
      live "/projects", ProjectsLive
      live "/agents", AgentsLive
      live "/models", ModelsLive
      live "/bots", ChannelsLive
      live "/integrations", IntegrationsLive
      live "/cron", ScheduledLive
      live "/board", BoardLive
      live "/watches", WatchesLive
      live "/commitments", CommitmentsLive
      live "/learn", LearningLive
      live "/usage", UsageLive
      live "/map", MapLive
      live "/traces", TracesLive
      live "/mcp", ToolServersLive
      live "/databases", DbConnectionsLive
      live "/http", HttpToolsLive
      live "/skills", SkillsLive
      live "/plugins", PluginsLive
      live "/hooks", HooksLive
      live "/tokens", TokensLive
      live "/config", ConfigLive
    end
  end

  # OpenAI-compatible API surface.
  scope "/v1", PepeWeb do
    pipe_through :v1_api

    get "/models", OpenAIController, :models
    post "/chat/completions", OpenAIController, :chat_completions
  end

  # Usage & billing reads. Same bearer token as /v1 above, plus the usage permission.
  scope "/v1/usage", PepeWeb do
    pipe_through [:v1_api, :usage_api]

    get "/", UsageController, :summary
    get "/events", UsageController, :events
    get "/runs", UsageController, :runs
    get "/runs/:id", UsageController, :run
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:pepe, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through [:fetch_session, :protect_from_forgery]

      live_dashboard "/dashboard", metrics: PepeWeb.Telemetry
    end
  end
end
