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

  # Crawler/SEO endpoints return plain text or XML. Do not run them through the
  # HTML-only :accepts negotiation in :browser, so agents requesting
  # /llms.txt or /robots.txt with `Accept: text/plain` do not get a 406.
  pipeline :crawler do
    plug :put_secure_browser_headers, %{
      "permissions-policy" => "camera=(), microphone=(self), geolocation=()"
    }
  end

  pipeline :language_zh do
    plug LanguageAppWeb.Plugs.PutLanguageSession, "zh"
  end

  pipeline :language_ru do
    plug LanguageAppWeb.Plugs.PutLanguageSession, "ru"
  end

  pipeline :language_es do
    plug LanguageAppWeb.Plugs.PutLanguageSession, "es"
  end

  pipeline :language_fr do
    plug LanguageAppWeb.Plugs.PutLanguageSession, "fr"
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Mobile JSON API (`/api/v1`): Bearer auth only, no session/CSRF. Media uses
  # the CORS-only pipeline so it can be fetched without an Authorization header.
  pipeline :mobile_cors_only do
    plug LanguageAppWeb.Plugs.MobileCORS
  end

  pipeline :mobile_api do
    plug LanguageAppWeb.Plugs.MobileCORS
    plug LanguageAppWeb.Plugs.MobileLanguage
    plug LanguageAppWeb.Plugs.FetchMobileUser
  end

  pipeline :mobile_api_auth do
    plug LanguageAppWeb.Plugs.MobileCORS
    plug LanguageAppWeb.Plugs.MobileLanguage
    plug LanguageAppWeb.Plugs.FetchMobileUser
    plug LanguageAppWeb.Plugs.RequireMobileUser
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

  # First-run study-language chooser. Available before a language is chosen;
  # once chosen it redirects to that language's home page.
  scope "/", LanguageAppWeb do
    pipe_through :browser

    get "/welcome", WelcomeController, :new
    post "/welcome", WelcomeController, :create
  end

  # Crawler and SEO text/XML endpoints (no HTML-only Accept negotiation).
  scope "/", LanguageAppWeb do
    pipe_through :crawler

    get "/robots.txt", SitemapController, :robots
    get "/sitemap.xml", SitemapController, :sitemap
    get "/llms.txt", SitemapController, :llms
  end

  # SEO, health, and legal endpoints.
  scope "/", LanguageAppWeb do
    pipe_through :browser

    get "/health", HealthController, :show
    get "/ping", HealthController, :ping
    get "/privacy", LegalController, :privacy
    get "/terms", LegalController, :terms
    get "/attribution", LegalController, :attribution
    get "/support", LegalController, :support
    get "/data-deletion", LegalController, :data_deletion
    get "/marketing", MarketingController, :show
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
      on_mount: [
        {LanguageAppWeb.LanguageHook, :require_language},
        {LanguageAppWeb.LanguageHook, :default_language},
        {LanguageAppWeb.UserAuth, :mount_current_scope}
      ] do
      live "/", LibraryLive, :index
      live "/car-mode", CarModeLive, :index
      live "/community", CommunityLive, :index
    end

    # Published story links are indexed in the sitemap and shared publicly;
    # they must render for cookieless crawlers/social clients without the
    # onboarding language gate.
    live_session :public_story,
      on_mount: [
        {LanguageAppWeb.LanguageHook, :default_language},
        {LanguageAppWeb.UserAuth, :mount_current_scope}
      ] do
      live "/stories/:id", ReaderLive, :show
    end
  end

  # Authenticated LiveView pages.
  scope "/", LanguageAppWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [
        {LanguageAppWeb.LanguageHook, :require_language},
        {LanguageAppWeb.LanguageHook, :default_language},
        {LanguageAppWeb.UserAuth, :ensure_authenticated}
      ] do
      live "/vocab", VocabLive, :index
      live "/vocab/tags", TagsLive, :index
      live "/vocab/categories", TagsLive, :legacy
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

  # Literal language-prefixed aliases (`/zh/...`, `/ru/...`, `/es/...`, `/fr/...`).
  # Literal segments avoid colliding with the admin `/:admin_prefix` scope.
  for {lang, pipeline} <- [
        {"zh", :language_zh},
        {"ru", :language_ru},
        {"es", :language_es},
        {"fr", :language_fr}
      ] do
    scope "/#{lang}", LanguageAppWeb do
      pipe_through [:browser, pipeline]

      live_session String.to_atom("#{lang}_current_user"),
        on_mount: [
          {LanguageAppWeb.LanguageHook, :require_language},
          {LanguageAppWeb.LanguageHook, :from_session},
          {LanguageAppWeb.UserAuth, :mount_current_scope}
        ] do
        live "/", LibraryLive, :index
        live "/car-mode", CarModeLive, :index
        live "/stories/:id", ReaderLive, :show
        live "/community", CommunityLive, :index
      end
    end

    scope "/#{lang}", LanguageAppWeb do
      pipe_through [:browser, pipeline, :require_authenticated_user]

      live_session String.to_atom("#{lang}_require_authenticated_user"),
        on_mount: [
          {LanguageAppWeb.LanguageHook, :require_language},
          {LanguageAppWeb.LanguageHook, :from_session},
          {LanguageAppWeb.UserAuth, :ensure_authenticated}
        ] do
        live "/vocab", VocabLive, :index
        live "/vocab/tags", TagsLive, :index
        live "/vocab/categories", TagsLive, :legacy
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
  end

  # Official Oban Web dashboard.  # Official Oban Web dashboard. Mounted at a static path because Oban Web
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
      on_mount: [
        {LanguageAppWeb.LanguageHook, :default_language},
        {LanguageAppWeb.AdminAuth, :ensure_admin_prefix}
      ] do
      live "/:admin_prefix", DashboardLive, :index
      live "/:admin_prefix/users", UsersLive, :index
      live "/:admin_prefix/users/:id", UserLive, :show
      live "/:admin_prefix/oban", ObanLive, :index
      live "/:admin_prefix/tools/:tool", ToolsLive, :show
    end
  end

  # Mobile media route: CORS only (players/HTMLMedia cannot send Bearer).
  scope "/api/v1", LanguageAppWeb.Mobile do
    pipe_through :mobile_cors_only

    get "/media/*key", MediaController, :show
  end

  # Mobile API public routes (optional Bearer; no session/CSRF).
  scope "/api/v1", LanguageAppWeb.Mobile do
    pipe_through :mobile_api

    post "/auth/register", AuthController, :register
    post "/auth/login", AuthController, :login
    get "/catalog", CatalogController, :index
    get "/dictionary", CatalogController, :dictionary
    get "/media-manifest", CatalogController, :media_manifest
    get "/community/stories", CommunityController, :index
    get "/community/levels", CommunityController, :levels
    get "/practice/config", PracticeController, :config
  end

  # Mobile API authenticated routes (Bearer required).
  scope "/api/v1", LanguageAppWeb.Mobile do
    pipe_through :mobile_api_auth

    delete "/auth/session", AuthController, :logout
    get "/me", MeController, :show
    delete "/me", MeController, :delete
    get "/sync", SyncController, :show
    post "/sync", SyncController, :update
    get "/community/liked", CommunityController, :liked
    post "/community/stories/:id/report", CommunityController, :report
    post "/community/stories/:id/upvote", CommunityController, :upvote
    post "/community/users/:username/block", CommunityController, :block
    delete "/community/users/:username/block", CommunityController, :block
    get "/custom/options", CustomStoryController, :options
    post "/custom/word-list/validate", CustomStoryController, :validate_word_list
    post "/custom/requests", CustomStoryController, :create
    get "/custom/requests", CustomStoryController, :index
    get "/custom/requests/:id", CustomStoryController, :show
    post "/listening/grade", ListeningController, :grade
    get "/listening/misses", ListeningController, :misses
    post "/practice/assess", PracticeController, :assess
    get "/practice/attempts/:id", PracticeController, :attempt
  end

  # Mobile API routes are declared above this catch-all.

  # Mobile API catch-all: unknown routes/methods get a JSON 404 envelope and
  # every OPTIONS preflight gets 204 + CORS headers.
  scope "/api/v1", LanguageAppWeb.Mobile do
    pipe_through :mobile_cors_only

    options "/", FallbackController, :options
    match :*, "/", FallbackController, :not_found
    options "/*path", FallbackController, :options
    match :*, "/*path", FallbackController, :not_found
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
