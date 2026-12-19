defmodule LanguageApp.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Local development/test storage keeps uploads under priv/static/uploads.
    # Production uses Cloudflare R2 and never writes local upload files.
    if LanguageApp.Storage.adapter() == LanguageApp.Storage.Local do
      LanguageApp.Storage.Local.ensure_root!()
    end

    children = [
      LanguageAppWeb.Telemetry,
      LanguageApp.Repo,
      {DNSCluster, query: Application.get_env(:language_app, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: LanguageApp.PubSub},
      LanguageApp.RateLimiter,
      LanguageApp.Practice.Concurrency,
      {Oban, Application.fetch_env!(:language_app, Oban)},
      # Start to serve requests, typically the last entry
      LanguageAppWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: LanguageApp.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    LanguageAppWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
