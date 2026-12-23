defmodule LanguageAppWeb.Router do
  use LanguageAppWeb, :router

  import LanguageAppWeb.UserAuth
  import Oban.Web.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {LanguageAppWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "permissions-policy" => "camera=(), microphone=(self), geolocation=()"
    }

    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Authenticated JSON API endpoints called from browser JS (fetch): keeps the
  # session/CSRF/user plugs from :browser but accepts JSON Accept headers.
  pipeline :practice_api do
    plug :accepts, ["json", "html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "permissions-policy" => "camera=(), microphone=(self), geolocation=()"
    }

    plug :fetch_current_scope_for_user
  end

  # SEO, health, and crawler endpoints.
  scope "/", LanguageAppWeb do
    pipe_through :browser

    get "/robots.txt", SitemapController, :robots
    get "/sitemap.xml", SitemapController, :sitemap
    get "/health", HealthController, :show
    get "/ping", HealthController, :ping
    get "/privacy", LegalController, :privacy
    get "/terms", LegalController, :terms
    post "/terms/accept", TermsController, :accept
  end

  # Auth pages: redirect already-authenticated users away.
  scope "/", LanguageAppWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    get "/users/register", UserRegistrationController, :new
    post "/users/register", UserRegistrationController, :create
    get "/users/log-in", UserSessionController, :new
    post "/users/log-in", UserSessionController, :create
  end

  # Logout.
  scope "/", LanguageAppWeb do
    pipe_through :browser

    delete "/users/log-out", UserSessionController, :delete
  end

  # Signed local-storage GET/PUT URLs (development/test only). These carry
  # their own short-lived HMAC signature instead of a session/CSRF token, so
  # they are mounted outside the browser pipeline.
  scope "/", LanguageAppWeb do
    get "/uploads/*path", UploadController, :show
    put "/uploads/*path", UploadController, :put
  end

  # Public LiveView pages (current_scope is assigned when signed in).
  scope "/", LanguageAppWeb do
    pipe_through :browser

    live_session :current_user,
      on_mount: [{LanguageAppWeb.UserAuth, :mount_current_scope}] do
      live "/", LibraryLive, :index
      live "/car-mode", CarModeLive, :index
      live "/stories/:id", ReaderLive, :show
      live "/community", CommunityLive, :index
    end
  end

  # Authenticated LiveView pages.
  scope "/", LanguageAppWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{LanguageAppWeb.UserAuth, :ensure_authenticated}] do
      live "/vocab", VocabLive, :index
      live "/vocab/review", FlashcardsLive, :review
      live "/vocab/tone-guess", ToneGuessLive, :index
      live "/vocab/listen", ListeningGameLive, :index
      live "/vocab/listen/numbers", NumbersListenLive, :index
      live "/vocab/listen/numbers/spot", NumberSpotLive, :index
      live "/practice", PracticeLive, :index
      live "/practice/setup", PracticeSetupLive, :index
      live "/settings", SettingsLive, :edit
      live "/account", AccountLive, :index
      live "/custom", CustomStoryLive, :new
      live "/custom/new/:kind", CustomStoryLive, :details
      live "/custom/stories", CustomStoryLive, :stories
    end
  end

  # Practice assessment endpoint (session-authenticated browser fetch,
  # application/json responses).
  scope "/", LanguageAppWeb do
    pipe_through [:practice_api, :require_authenticated_user]

    post "/practice/assess", PracticeController, :assess
  end

  # Official Oban Web dashboard. Mounted at a static path because Oban Web
  # bakes its mount path into generated links; the admin portal embeds it at
  # /<ADMIN_PREFIX>/oban. Protected by the same admin gates as the portal.
  scope "/", LanguageAppWeb do
    pipe_through [
      :browser,
      LanguageAppWeb.AdminBasicAuth
    ]

    oban_dashboard("/oban-web", resolver: LanguageAppWeb.AdminObanResolver)
  end

  # Admin portal. The public URL prefix is configured at runtime via
  # ADMIN_PREFIX; the dynamic :admin_prefix segment plus AdminPrefix plug
  # validate it against config, and links use LanguageAppWeb.AdminRoutes.path/1.
  scope "/", LanguageAppWeb.Admin do
    pipe_through [
      :browser,
      LanguageAppWeb.AdminPrefix,
      LanguageAppWeb.AdminBasicAuth
    ]

    live_session :admin,
      on_mount: [{LanguageAppWeb.AdminAuth, :ensure_admin_prefix}] do
      live "/:admin_prefix", DashboardLive, :index
      live "/:admin_prefix/users", UsersLive, :index
      live "/:admin_prefix/users/:id", UserLive, :show
      live "/:admin_prefix/oban", ObanLive, :index
      live "/:admin_prefix/tools/:tool", ToolsLive, :show
    end
  end

  # Other scopes may use custom stacks.
  # scope "/api", LanguageAppWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:language_app, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: LanguageAppWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
