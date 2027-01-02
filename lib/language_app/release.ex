defmodule LanguageApp.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.

  `setup/0` runs on every boot (see `rel/overlays/bin/server`) before Phoenix
  starts:

    1. applies pending migrations;
    2. imports the HSK dictionary only when `dictionary_entries` is empty;
    3. imports full CC-CEDICT only when `cedict_entries` is empty;
    4. incrementally restores any manifest seed stories missing from the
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

  import Ecto.Query

  alias LanguageApp.Content.{
    CedictImport,
    FrenchImport,
    HskImport,
    RussianImport,
    SeedAssetCacheBackfill,
    SeedAssets,
    SeedManifest,
    SpanishImport,
    WordAudio
  }

  alias LanguageApp.Languages
  alias LanguageApp.MobileAPI.{ContentIds, MediaManifest, SeedReadiness}
  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.{CedictEntry, DictionaryEntry}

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
            sync_all()
          end)

        summary
      end)

    log_setup_summary(db_summaries)
    write_manifest_index_safely()
    :ok
  end

  defp write_manifest_index_safely do
    Enum.each(["zh", "ru", "es", "fr"], fn language ->
      try do
        if File.exists?(ContentIds.manifest_path(language)) do
          ContentIds.write_manifest_index!(language)
        end
      rescue
        error ->
          Logger.warning(
            "Could not cache compact seed manifest index for #{language}: " <>
              Exception.message(error)
          )
      end
    end)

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
    base_opts = seed_asset_opts(opts)
    explicit_root? = Keyword.has_key?(opts, :seed_audio_root) or Keyword.has_key?(opts, :root)

    languages =
      cond do
        explicit_root? ->
          [Languages.code_or_default(Keyword.get(opts, :language, "zh"))]

        true ->
          Enum.filter(["zh", "ru", "es", "fr"], fn language ->
            language == "zh" or File.dir?(SeedAssets.default_root(language))
          end)
      end

    {summary, linked} =
      Enum.reduce(languages, {%{uploaded: 0, skipped: 0, failed: []}, 0}, fn language,
                                                                             {acc, linked_acc} ->
        root =
          Keyword.get(opts, :seed_audio_root) || Keyword.get(opts, :root) ||
            SeedAssets.default_root(language)

        prefix = Languages.data(language)[:storage_prefix] || "seed"

        lang_opts =
          if explicit_root? do
            base_opts
          else
            base_opts
            |> Keyword.put(:root, root)
            |> Keyword.put(:language, language)
            |> Keyword.put(:key_prefix, prefix)
          end

        lang_summary = SeedAssets.sync!(lang_opts)

        lang_linked =
          WordAudio.link_seed_audio!(
            root: root,
            prefix: prefix,
            language: language
          )

        {
          %{
            uploaded: acc.uploaded + lang_summary.uploaded,
            skipped: acc.skipped + lang_summary.skipped,
            failed: acc.failed ++ lang_summary.failed
          },
          linked_acc + lang_linked
        }
      end)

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
  Imports the HSK dictionary and full CC-CEDICT if empty, and restores only
  seed manifest stories that are not already present in the database. Returns
  a summary map with the `SeedManifest.restore_missing!/2` counts plus
  `:dictionary_imported` and `:cedict_imported`.

  Options (used by tests and tooling):

    * `:manifest_path` - seed manifest path (default in release priv dir)
    * `:dictionary_path` - HSK dataset path (default in release priv dir)
    * `:cedict_path` - CC-CEDICT gzip/plain path (default in release priv dir)
    * `:auto_import_hsk` - import HSK when dictionary is empty (default true)
    * `:auto_import_cedict` - import CC-CEDICT when `cedict_entries` is empty
      (default true)
    * `:entry_map` - forwarded to `SeedManifest.restore_missing!/2`
    * `:seed_audio_root` - seed asset root used to discover word clips
    * `:link_word_audio` - force/skip linking seed word clips (defaults to true
      for local storage, false for R2 where linking runs after a successful
      `sync_seed_assets/1` upload)
  """
  @spec sync(keyword()) :: map()
  def sync(opts \\ []) do
    priv = priv_dir()
    language = Keyword.get(opts, :language, "zh")

    language = Languages.code_or_default(language)
    data = Languages.data(language)

    default_manifest = Path.join(priv, data[:manifest_priv_relative])
    default_dictionary = Path.join(priv, data[:dictionary_priv_relative])

    manifest_path = Keyword.get(opts, :manifest_path, default_manifest)
    dictionary_path = Keyword.get(opts, :dictionary_path, default_dictionary)

    cedict_path =
      Keyword.get(
        opts,
        :cedict_path,
        Path.join(priv, "data/cedict_1_0_ts_utf-8_mdbg.txt.gz")
      )

    dictionary_imported = maybe_import_dictionary!(dictionary_path, opts, language)

    cedict_imported =
      if language == "zh" do
        maybe_import_cedict!(cedict_path, opts)
      else
        0
      end

    manifest = SeedManifest.load!(manifest_path)

    manifest =
      Map.put_new(manifest, "language", language)

    stats = SeedManifest.restore_missing!(manifest, Keyword.put(opts, :language, language))

    stats =
      stats
      |> Map.put(:dictionary_imported, dictionary_imported)
      |> Map.put(:cedict_imported, cedict_imported)
      |> Map.put(:word_audio_linked, maybe_link_seed_audio!(opts))
      |> Map.put(:language, language)

    stats
  end

  @doc """
  Synchronizes all supported languages that have packaged data or existing DB
  rows. Chinese is always attempted; Russian is included when its dictionary or
  manifest exists (or Russian dictionary rows already exist). Returns aggregate
  counts plus a `:languages` map with per-language summaries.
  """
  def sync_all(opts \\ []) do
    priv = priv_dir()

    languages =
      Enum.filter(["zh", "ru", "es", "fr"], fn language ->
        language == "zh" or language_sync_available?(priv, opts, language)
      end)

    summaries =
      Map.new(languages, fn language ->
        language_opts =
          opts
          |> Keyword.delete(:manifest_path)
          |> Keyword.delete(:dictionary_path)
          |> Keyword.put(:language, language)

        {language, sync(language_opts)}
      end)

    totals =
      summaries
      |> Map.values()
      |> Enum.reduce(
        %{
          stories: 0,
          chapters: 0,
          sentences: 0,
          tokens: 0,
          skipped: 0,
          existing: 0,
          dictionary_imported: 0,
          cedict_imported: 0,
          word_audio_linked: 0
        },
        fn summary, acc ->
          Map.new(acc, fn {key, value} ->
            {key, value + Map.get(summary, key, 0)}
          end)
        end
      )

    Map.put(totals, :languages, summaries)
  end

  defp language_sync_available?(priv, opts, language) do
    manifest_exists? =
      Keyword.has_key?(opts, :manifest_path) and File.exists?(opts[:manifest_path])

    dictionary_exists? =
      Keyword.has_key?(opts, :dictionary_path) and File.exists?(opts[:dictionary_path])

    data = Languages.data(language)

    packaged? =
      File.exists?(Path.join(priv, data[:manifest_priv_relative])) or
        File.exists?(Path.join(priv, data[:dictionary_priv_relative]))

    db_rows? =
      try do
        Repo.aggregate(
          from(d in DictionaryEntry, where: d.language_code == ^language),
          :count,
          :id
        ) > 0
      rescue
        _ -> false
      end

    manifest_exists? or dictionary_exists? or packaged? or db_rows?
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
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, fn _repo -> sync_all() end)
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

  defp link_opts(opts, language \\ nil) do
    language = language || Keyword.get(opts, :language, "zh")
    language = Languages.code_or_default(language)
    prefix = Languages.data(language)[:storage_prefix] || "seed"
    root = Keyword.get(opts, :seed_audio_root) || SeedAssets.default_root(language)
    [root: root, prefix: prefix, language: language]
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

  defp maybe_import_dictionary!(path, opts, language) do
    existing_count =
      Repo.aggregate(
        from(d in DictionaryEntry, where: d.language_code == ^language),
        :count,
        :id
      )

    if existing_count == 0 and Keyword.get(opts, :auto_import_hsk, true) do
      report =
        case language do
          "ru" -> RussianImport.import_file!(path)
          "es" -> SpanishImport.import_file!(path)
          "fr" -> FrenchImport.import_file!(path)
          _ -> HskImport.import_file!(path)
        end

      report.unique_entries
    else
      0
    end
  end

  defp maybe_import_cedict!(path, opts) do
    if Repo.aggregate(CedictEntry, :count) == 0 and
         Keyword.get(opts, :auto_import_cedict, true) do
      report = CedictImport.import_file!(path)
      report.upserted
    else
      0
    end
  end

  defp log_setup_summary(db_summaries) do
    db = List.first(db_summaries) || %{}

    Logger.info(
      "Release setup complete: " <>
        "dictionary_imported=#{Map.get(db, :dictionary_imported, 0)} " <>
        "cedict_imported=#{Map.get(db, :cedict_imported, 0)} " <>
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
