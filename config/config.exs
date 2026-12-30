# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :language_app,
  ecto_repos: [LanguageApp.Repo],
  generators: [timestamp_type: :utc_datetime]

# Admin portal defaults. All values are overridden at runtime from
# ADMIN_PREFIX, ADMIN_USERNAME, and ADMIN_PASSWORD in config/runtime.exs.
config :language_app, :admin_prefix, "admin"
config :language_app, :admin_basic_auth, nil

# Cloudflare Turnstile defaults. Development uses Cloudflare's always-pass
# test keys (config/dev.exs); production reads TURNSTILE_SITE_KEY and
# TURNSTILE_SECRET_KEY in config/runtime.exs.
config :language_app, :turnstile,
  site_key: nil,
  secret_key: nil,
  verify: true

# Lifetime of the signed session cookie in seconds. Matches the 14-day
# database-backed session token validity (LanguageApp.Accounts.UserToken) so
# login persists across browser restarts and deployments instead of being
# dropped as a browser-session-only cookie.
config :language_app, :session_max_age_seconds, 14 * 24 * 60 * 60

# Shared SQLite settings for all environments. The database file path is
# configured per environment in config/dev.exs, config/test.exs, and via
# DATABASE_PATH in config/runtime.exs.
config :language_app, LanguageApp.Repo,
  journal_mode: :wal,
  busy_timeout: 5000,
  foreign_keys: :on

# Configure Oban with the SQLite3 (Lite) engine. The jobs table is created by
# the migration in priv/repo/migrations. Queue concurrency is intentionally
# conservative for the single-node SQLite MVP. Queues:
#   * :default      - general/lightweight jobs
#   * :content      - LLM story generation/import jobs
#   * :audio        - TTS/audio generation jobs
#   * :verification - AI verifier / validation jobs
# In test, Oban runs with `testing: :manual` (see config/test.exs).
config :language_app, Oban,
  engine: Oban.Engines.Lite,
  repo: LanguageApp.Repo,
  queues: [default: 10, content: 5, audio: 5, verification: 3],
  # Rescue jobs left in `executing` when the node restarts mid-run (e.g. OOM
  # kill or deploy). Without Lifeline those jobs stay `executing` forever.
  lifeline: Oban.Lifeline,
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       # Link saved vocabulary to matching published-story sentences.
       {"*/15 * * * *", LanguageApp.Content.Workers.LinkVocabToStoriesWorker},
       # WAL-safe SQLite snapshot uploaded to private object storage.
       {"0 3 * * *", LanguageApp.Backup.Worker}
     ]}
  ]

# Object storage abstraction. Development and test use local disk under
# priv/static/uploads served through short-lived HMAC-signed /uploads/... URLs;
# production is switched to Cloudflare R2 in config/runtime.exs. Both adapters
# keep objects private; URLs are short-lived signed URLs generated server-side.
config :language_app, LanguageApp.Storage,
  adapter: LanguageApp.Storage.Local,
  local: [
    root: Path.expand("../priv/static/uploads", __DIR__),
    url_prefix: "/uploads"
  ]

# Configure the endpoint
config :language_app, LanguageAppWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: LanguageAppWeb.ErrorHTML, json: LanguageAppWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: LanguageApp.PubSub,
  live_view: [signing_salt: "YlZdGAEG"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Pronunciation assessment boundary (TonePerfect behind Practice.Assessment).
# Secrets are injected at runtime from TONEPERFECT_API_KEY (see
# config/runtime.exs); keys must never be committed or logged. Test keys start
# with "tp_test_" and live keys start with "tp_live_".
config :language_app, LanguageApp.Practice,
  rate_limit: 30,
  rate_window_ms: 600_000,
  max_concurrency: 2

# Rollback switch for pronunciation practice. Set PRACTICE_ENABLED=false in the
# runtime environment to disable recording/assessment without removing the API
# key or feature code (missing key also disables assessment).
config :language_app, :practice_enabled, true

config :language_app, LanguageApp.Practice.Assessment,
  adapter: LanguageApp.Practice.Assessment.TonePerfect,
  base_url: "https://api.toneperfect.app",
  open_timeout_ms: 10_000,
  receive_timeout_ms: 30_000,
  retry_count: 1,
  retry_delay_ms: 250,
  user_agent: "language_app/1.0 (TonePerfect assessment)"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :language_app, LanguageApp.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  language_app: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  language_app: [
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

# Filter sensitive values from logs/inspect output.
config :phoenix, :filter_parameters, [
  "password",
  "password_confirmation",
  "token",
  "secret",
  "key",
  "authorization",
  "toneperfect_api_key",
  "tonperfect_api_key",
  "toneperfect",
  "tonperfect"
]

# Password hashing work factor. OWASP recommends at least 210,000 iterations
# for PBKDF2-HMAC-SHA512. Production can override via PBKDF2_ROUNDS (see
# config/runtime.exs); tests use rounds: 1 in config/test.exs for speed.
config :pbkdf2_elixir, rounds: 210_000

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
