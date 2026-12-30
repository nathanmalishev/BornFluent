import Config

# Load the untracked .env file (if present) for dev/test without overriding
# variables that are already set in the real environment. Never load .env in
# production: production secrets must come from real environment variables or
# a secret manager. Never log the values: the file contains provider keys.
if config_env() != :prod do
  dotenv_path = Path.expand("../.env", __DIR__)

  if File.exists?(dotenv_path) do
    dotenv_path
    |> Dotenvy.source!()
    |> Enum.each(fn {key, value} ->
      if is_nil(System.get_env(key)), do: System.put_env(key, value)
    end)
  end
end

# Admin portal configuration. ADMIN_PREFIX is the URL prefix for the portal
# ("admin" by default). ADMIN_USERNAME and ADMIN_PASSWORD are required for the
# portal's HTTP Basic Auth gate; when either is missing, admin requests are
# rejected with 401. No learner/user login is required for admin access.
admin_prefix =
  case System.get_env("ADMIN_PREFIX") do
    nil -> "admin"
    value -> value |> String.trim() |> String.trim("/")
  end

admin_prefix = if admin_prefix == "", do: "admin", else: admin_prefix

if String.contains?(admin_prefix, "/") do
  raise "ADMIN_PREFIX must be a single URL path segment, got: #{inspect(admin_prefix)}"
end

admin_prefix = LanguageAppWeb.AdminRoutes.validate_prefix!(admin_prefix)

config :language_app, :admin_prefix, admin_prefix

admin_username = System.get_env("ADMIN_USERNAME")
admin_password = System.get_env("ADMIN_PASSWORD")

admin_basic_auth =
  if admin_username not in [nil, ""] and admin_password not in [nil, ""] do
    %{username: admin_username, password: admin_password}
  else
    nil
  end

config :language_app, :admin_basic_auth, admin_basic_auth

# Cloudflare Turnstile registration verification. Development defaults to
# Cloudflare's always-pass test keys; production requires real keys.
base_turnstile = Application.get_env(:language_app, :turnstile, [])

turnstile_env = fn name, fallback ->
  case System.get_env(name) do
    nil -> fallback
    value -> if String.trim(value) == "", do: fallback, else: String.trim(value)
  end
end

turnstile_site_key = turnstile_env.("TURNSTILE_SITE_KEY", base_turnstile[:site_key])

turnstile_secret_key =
  turnstile_env.("TURNSTILE_SECRET_KEY", base_turnstile[:secret_key])

if config_env() == :prod do
  missing_turnstile =
    for {name, value} <- [
          {"TURNSTILE_SITE_KEY", turnstile_site_key},
          {"TURNSTILE_SECRET_KEY", turnstile_secret_key}
        ],
        value in [nil, ""],
        do: name

  if missing_turnstile != [] do
    raise """
    Missing production Turnstile configuration: #{Enum.join(missing_turnstile, ", ")}.
    Set the TURNSTILE_* environment variables to protect registration.
    """
  end
end

config :language_app, :turnstile,
  site_key: turnstile_site_key,
  secret_key: turnstile_secret_key,
  verify: if(config_env() == :prod, do: true, else: Keyword.get(base_turnstile, :verify, true)),
  verify_url: Keyword.get(base_turnstile, :verify_url),
  http_client: Keyword.get(base_turnstile, :http_client)

# TonePerfect pronunciation assessment runtime settings. Keys come from the
# environment only (never committed or logged). An absent key is safe: the
# adapter returns {:error, {:toneperfect, :not_configured}} instead of
# crashing at boot. Test keys start with "tp_test_"; live keys with "tp_live_".
toneperfect_api_key =
  case System.get_env("TONEPERFECT_API_KEY") do
    nil ->
      nil

    value ->
      case String.trim(value) do
        "" -> nil
        trimmed -> trimmed
      end
  end

if toneperfect_api_key do
  config :language_app, LanguageApp.Practice.Assessment, api_key: toneperfect_api_key
end

case System.get_env("TONEPERFECT_BASE_URL") do
  nil ->
    :ok

  value ->
    case String.trim(value) do
      "" -> :ok
      url -> config :language_app, LanguageApp.Practice.Assessment, base_url: url
    end
end

# Optional practice rollback flag. Unset/true keeps Practice enabled (subject
# to TonePerfect key availability); false/0/no/off disables assessment and
# recording while leaving items browsable.
case System.get_env("PRACTICE_ENABLED") do
  nil ->
    :ok

  value ->
    case String.downcase(String.trim(value)) do
      v when v in ["false", "0", "no", "off"] ->
        config :language_app, :practice_enabled, false

      v when v in ["true", "1", "yes", "on"] ->
        config :language_app, :practice_enabled, true

      _ ->
        :ok
    end
end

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
#     PHX_SERVER=true bin/language_app start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :language_app, LanguageAppWeb.Endpoint, server: true
end

config :language_app, LanguageAppWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :language_app, LanguageAppWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/language_app_web/router\.ex$"E,
        ~r"lib/language_app_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  # Run seed media sync after the HTTP endpoint starts so a large seed asset
  # catalog never blocks health checks or Fly deploys.
  config :language_app, :sync_seed_assets_on_boot, true

  # Optional PBKDF2 work-factor override. It may be raised above the OWASP
  # baseline but never lowered below 210,000 rounds.
  case System.get_env("PBKDF2_ROUNDS") do
    nil ->
      :ok

    value ->
      case Integer.parse(String.trim(value)) do
        {rounds, ""} when rounds >= 210_000 ->
          config :pbkdf2_elixir, rounds: rounds

        _ ->
          raise "PBKDF2_ROUNDS must be an integer >= 210000, got: #{inspect(value)}"
      end
  end

  database_path = System.get_env("DATABASE_PATH") || Path.expand("language_app_prod.db")
  File.mkdir_p!(Path.dirname(database_path))

  config :language_app, LanguageApp.Repo,
    database: database_path,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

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

  host = System.get_env("PHX_HOST") || "example.com"

  config :language_app, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Cloudflare R2 (private bucket) for production object storage. Presigned
  # GET/PUT URLs are generated server-side; no public base URL is required.
  r2_values = %{
    "R2_ACCOUNT_ID" => System.get_env("R2_ACCOUNT_ID"),
    "R2_BUCKET" => System.get_env("R2_BUCKET"),
    "R2_ACCESS_KEY_ID" => System.get_env("R2_ACCESS_KEY_ID"),
    "R2_SECRET_ACCESS_KEY" => System.get_env("R2_SECRET_ACCESS_KEY")
  }

  missing_r2 =
    for {name, value} <- r2_values, value in [nil, ""], do: name

  if missing_r2 != [] do
    raise """
    Missing production storage configuration: #{Enum.join(missing_r2, ", ")}.
    Set the R2_* environment variables to use Cloudflare R2 for object storage.
    """
  end

  config :language_app, LanguageApp.Storage,
    adapter: LanguageApp.Storage.R2,
    r2: [
      account_id: r2_values["R2_ACCOUNT_ID"],
      bucket: r2_values["R2_BUCKET"],
      access_key_id: r2_values["R2_ACCESS_KEY_ID"],
      secret_access_key: r2_values["R2_SECRET_ACCESS_KEY"]
    ]

  check_origin =
    LanguageAppWeb.OriginPolicy.allowed_origins(
      host: host,
      fly_app: System.get_env("FLY_APP_NAME") || "bornfluent",
      extra: String.split(System.get_env("CHECK_ORIGIN_EXTRA") || "", ",", trim: true)
    )

  config :language_app, LanguageAppWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    check_origin: check_origin,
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
  #     config :language_app, LanguageAppWeb.Endpoint,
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
  #     config :language_app, LanguageAppWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :language_app, LanguageApp.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
