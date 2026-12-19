import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :language_app, LanguageApp.Repo,
  database:
    Path.expand("../language_app_test#{System.get_env("MIX_TEST_PARTITION")}.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :language_app, LanguageAppWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "t/L1xqPE14Z58ThrZi/cRJ9gALBGm78vywSA0K0a+CdLQwkf2r6Zjyx8xIc/mdnM",
  server: false

# In test we don't send emails
config :language_app, LanguageApp.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Run Oban in manual mode during tests; jobs are inserted but not executed
# automatically. Use Oban.Testing helpers (perform_job/2, assert_enqueued/1).
config :language_app, Oban, testing: :manual

# Start Oban Met in manual mode so the embedded Oban Web dashboard can mount.
config :oban_met, auto_testing_modes: [:disabled, :manual]

# Never call the real TonePerfect API from tests; use the deterministic Fake.
config :language_app, LanguageApp.Practice.Assessment,
  adapter: LanguageApp.Practice.Assessment.Fake

# Do not trigger Azure word-audio generation automatically in tests; tests
# that exercise async audio override this with injected Req options.
config :language_app, LanguageApp.Practice.WordAudio, auto_generate: false

# Keep password hashing fast in tests. Never use this value in production.
config :pbkdf2_elixir, rounds: 1

# Cloudflare Turnstile test keys. Verification is bypassed by default in
# tests; verification-specific tests enable it with a stubbed HTTP client.
config :language_app, :turnstile,
  site_key: "1x00000000000000000000AA",
  secret_key: "1x0000000000000000000000000000000AA",
  verify: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
