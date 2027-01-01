defmodule LanguageApp.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Logger

  @impl true
  def start(_type, _args) do
    # Local development/test storage keeps uploads under priv/static/uploads.
    # Production uses Cloudflare R2 and never writes local upload files.
    if LanguageApp.Storage.adapter() == LanguageApp.Storage.Local do
      LanguageApp.Storage.Local.ensure_root!()
    else
      # Remote storage must finish the boot seed-asset sync before the media
      # manifest advertises packaged keys as available.
      LanguageApp.MobileAPI.SeedReadiness.mark_unready()
    end

    # Load the static Chinese component/etymology dataset once at boot so the
    # first reader request never pays JSON file parsing on the hot path.
    _ = LanguageApp.Content.HanziComponents.all()

    children = [
      LanguageAppWeb.Telemetry,
      LanguageApp.Repo,
      {DNSCluster, query: Application.get_env(:language_app, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: LanguageApp.PubSub},
      LanguageApp.RateLimiter,
      LanguageApp.Practice.Concurrency,
      {Oban, Application.fetch_env!(:language_app, Oban)},
      {Task.Supervisor, name: LanguageApp.TaskSupervisor},
      # Start to serve requests, typically the last entry
      LanguageAppWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: LanguageApp.Supervisor]
    result = Supervisor.start_link(children, opts)

    if match?({:ok, _}, result) do
      _ = LanguageApp.Content.WordAudioJobNotifier.attach()
      _ = LanguageApp.Content.WordLookupJobNotifier.attach()
      maybe_start_seed_asset_sync()
      maybe_warm_media_manifest()
    end

    result
  end

  defp maybe_warm_media_manifest do
    if Application.get_env(:language_app, :warm_media_manifest_on_boot, false) and
         LanguageApp.MobileAPI.SeedReadiness.ready?() do
      case Task.Supervisor.start_child(LanguageApp.TaskSupervisor, fn ->
             LanguageApp.MobileAPI.MediaManifest.manifest()
           end) do
        {:ok, _pid} ->
          :ok

        {:error, reason} ->
          Logger.warning("Could not warm media manifest: #{inspect(reason)}")
      end
    end

    :ok
  end

  defp maybe_start_seed_asset_sync do
    if Application.get_env(:language_app, :sync_seed_assets_on_boot, false) do
      case Task.Supervisor.start_child(LanguageApp.TaskSupervisor, fn ->
             LanguageApp.Release.sync_seed_assets_safely()
           end) do
        {:ok, _pid} ->
          :ok

        {:error, reason} ->
          Logger.error("Could not start seed asset sync task: #{inspect(reason)}")
      end
    end

    :ok
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    LanguageAppWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
