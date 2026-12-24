defmodule LanguageApp.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.

  `setup/0` runs on every boot (see `rel/overlays/bin/server`) before Phoenix
  starts:

    1. applies pending migrations;
    2. imports the HSK dictionary only when `dictionary_entries` is empty;
    3. incrementally restores any manifest seed stories missing from the
       database (`SeedManifest.restore_missing!/2`) without touching existing
       stories, chapters, sentences, tokens, users, progress or settings.

  After Phoenix starts listening, `LanguageApp.Application` runs
  `sync_seed_assets_safely/0` in a background task to upload missing/changed
  seed media from the release image to object storage (`SeedAssets.sync!/1`, a
  no-op for local storage, R2 in production). Keeping asset sync off the boot
  path means a large seed catalog never blocks health checks or deploys.

  It logs concise summaries with no secrets.
  """
  @app :language_app

  require Logger

  alias LanguageApp.Content.{
    HskImport,
    SeedAssetCacheBackfill,
    SeedAssets,
    SeedManifest,
    WordAudio
  }

  alias LanguageApp.MobileAPI.{ContentIds, MediaManifest, SeedReadiness}
  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.DictionaryEntry

  @doc """
  Migrates the database and incrementally syncs dictionary/seed stories.
  Intended to run on boot in production before the app starts. Existing data
  (including users and progress) is preserved. Seed media sync runs after boot
  in the background via `sync_seed_assets_safely/0`.
  """
  def setup do
    load_app()

    db_summaries =
      Enum.map(repos(), fn repo ->
        {:ok, summary, _pid} =
          Ecto.Migrator.with_repo(repo, fn repo ->
            Ecto.Migrator.run(repo, :up, all: true)
            sync()
          end)

        summary
      end)

    log_setup_summary(db_summaries)
    write_manifest_index_safely()
    :ok
  end

  defp write_manifest_index_safely do
    try do
      ContentIds.write_manifest_index!()
    rescue
      error ->
        Logger.warning(
          "Could not cache compact seed manifest index: " <> Exception.message(error)
        )
    end

    :ok
  end

  @doc """
  Synchronizes seed media from the release image to configured object storage.

  Called in a background task by `LanguageApp.Application` after the HTTP
  endpoint starts, so large seed asset catalogs do not block boot or health
  checks.
  """
  @spec sync_seed_assets(keyword()) :: SeedAssets.summary()
  def sync_seed_assets(opts \\ []) do
    load_app()
    summary = SeedAssets.sync!(seed_asset_opts(opts))
    linked = WordAudio.link_seed_audio!(link_opts(opts))

    SeedReadiness.mark_ready()

    Logger.info(
      "Seed asset sync complete: " <>
        "seed_assets_uploaded=#{summary.uploaded} " <>
        "seed_assets_skipped=#{summary.skipped} " <>
        "word_audio_linked=#{linked}"
    )

    summary
  end

  @doc """
  Re-uploads packaged seed assets so existing object-storage objects receive
  current upload metadata (`cache-control`). Run once after upgrading from an
  older release that uploaded objects without cache metadata:

      /app/bin/language_app eval 'LanguageApp.Release.backfill_cache_control()'

  See `LanguageApp.Content.SeedAssetCacheBackfill` for options.
  """
  @spec backfill_cache_control(keyword()) :: SeedAssetCacheBackfill.summary()
  def backfill_cache_control(opts \\ []) do
    load_app()
    summary = SeedAssetCacheBackfill.run(opts)

    Logger.info(
      "Seed asset cache-control backfill complete: " <>
        "total=#{summary.total} uploaded=#{summary.uploaded} failed=#{length(summary.failed)}"
    )

    summary
  end

  @default_initial_sync_backoff_ms 5_000
  @default_max_sync_backoff_ms 300_000

  @doc """
  Runs `sync_seed_assets/0` and logs (instead of raising) failures. Intended
  for the background boot task so a sync error never crashes the application.

  Failed attempts are retried with exponential backoff while readiness stays
  false, so a transient R2/upload failure does not leave the media manifest
  unavailable until the next restart.
  """
  @spec sync_seed_assets_safely(keyword()) :: SeedAssets.summary() | {:error, String.t()}
  def sync_seed_assets_safely(opts \\ []) do
    sync_opts =
      Keyword.drop(opts, [
        :sync_fun,
        :max_attempts,
        :initial_backoff_ms,
        :max_backoff_ms,
        :sleep_fun
      ])

    sync_fun = Keyword.get(opts, :sync_fun, fn -> sync_seed_assets(sync_opts) end)
    max_attempts = Keyword.get(opts, :max_attempts, :infinity)

    initial_backoff =
      Keyword.get(opts, :initial_backoff_ms, @default_initial_sync_backoff_ms)

    max_backoff = Keyword.get(opts, :max_backoff_ms, @default_max_sync_backoff_ms)
    sleep_fun = Keyword.get(opts, :sleep_fun, &Process.sleep/1)

    do_sync_seed_assets_safely(
      sync_fun,
      1,
      initial_backoff,
      max_backoff,
      max_attempts,
      sleep_fun
    )
  end

  defp do_sync_seed_assets_safely(
         sync_fun,
         attempt,
         backoff_ms,
         max_backoff_ms,
         max_attempts,
         sleep_fun
       ) do
    Logger.info("Seed asset sync started in background (attempt #{attempt})")

    try do
      summary = sync_fun.()
      SeedReadiness.mark_ready()
      _ = MediaManifest.warm()
      summary
    rescue
      error ->
        Logger.error(
          "Seed asset sync failed (attempt #{attempt}): " <>
            Exception.format(:error, error, __STACKTRACE__)
        )

        if is_integer(max_attempts) and attempt >= max_attempts do
          {:error, Exception.message(error)}
        else
          sleep_fun.(backoff_ms)

          do_sync_seed_assets_safely(
            sync_fun,
            attempt + 1,
            min(backoff_ms * 2, max_backoff_ms),
            max_backoff_ms,
            max_attempts,
            sleep_fun
          )
        end
    end
  end

  @doc """
  Imports the HSK dictionary if empty and restores only seed manifest stories
  that are not already present in the database. Returns a summary map with the
  `SeedManifest.restore_missing!/2` counts plus `:dictionary_imported`.

  Options (used by tests and tooling):

    * `:manifest_path` - seed manifest path (default in release priv dir)
    * `:dictionary_path` - HSK dataset path (default in release priv dir)
    * `:auto_import_hsk` - import when dictionary is empty (default true)
    * `:entry_map` - forwarded to `SeedManifest.restore_missing!/2`
    * `:seed_audio_root` - seed asset root used to discover word clips
    * `:link_word_audio` - force/skip linking seed word clips (defaults to true
      for local storage, false for R2 where linking runs after a successful
      `sync_seed_assets/1` upload)
  """
  @spec sync(keyword()) :: map()
  def sync(opts \\ []) do
    priv = priv_dir()

    manifest_path =
      Keyword.get(opts, :manifest_path, Path.join(priv, "repo/seed_data/stories.json"))

    dictionary_path =
      Keyword.get(opts, :dictionary_path, Path.join(priv, "data/hsk_words.json"))

    dictionary_imported = maybe_import_dictionary!(dictionary_path, opts)
    manifest = SeedManifest.load!(manifest_path)
    stats = SeedManifest.restore_missing!(manifest, opts)

    stats =
      stats
      |> Map.put(:dictionary_imported, dictionary_imported)
      |> Map.put(:word_audio_linked, maybe_link_seed_audio!(opts))

    stats
  end

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def seed do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, fn _repo -> sync() end)
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp maybe_link_seed_audio!(opts) do
    default? = Storage.adapter() != Storage.R2

    if Keyword.get(opts, :link_word_audio, default?) do
      WordAudio.link_seed_audio!(link_opts(opts))
    else
      0
    end
  end

  defp link_opts(opts) do
    case Keyword.fetch(opts, :seed_audio_root) do
      {:ok, root} -> [root: root]
      :error -> []
    end
  end

  defp seed_asset_opts(opts) do
    root = Keyword.get(opts, :seed_audio_root)
    opts = Keyword.drop(opts, [:seed_audio_root, :link_word_audio])

    if is_binary(root) and not Keyword.has_key?(opts, :root) do
      Keyword.put(opts, :root, root)
    else
      opts
    end
  end

  defp maybe_import_dictionary!(path, opts) do
    if Repo.aggregate(DictionaryEntry, :count) == 0 and
         Keyword.get(opts, :auto_import_hsk, true) do
      report = HskImport.import_file!(path)
      report.unique_entries
    else
      0
    end
  end

  defp log_setup_summary(db_summaries) do
    db = List.first(db_summaries) || %{}

    Logger.info(
      "Release setup complete: " <>
        "dictionary_imported=#{Map.get(db, :dictionary_imported, 0)} " <>
        "stories_restored=#{Map.get(db, :stories, 0)} " <>
        "stories_skipped=#{Map.get(db, :skipped, 0)} " <>
        "seed_assets=syncing_in_background"
    )
  end

  defp priv_dir do
    case :code.priv_dir(@app) do
      path when is_list(path) -> List.to_string(path)
      path when is_binary(path) -> path
      {:error, reason} -> raise "could not resolve #{@app} priv directory: #{inspect(reason)}"
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    # `release eval` does not start dependency applications. Req needs its
    # application (Req.Application) running so the `Req.Finch` pool registry
    # exists before `SeedAssets.sync!/1` issues R2 GET/HEAD/PUT requests.
    Application.ensure_all_started(:req)
    Application.ensure_loaded(@app)
  end
end
