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
       stories, chapters, sentences, tokens, users, progress or settings;
    4. uploads missing/changed seed media from the release image to object
       storage (`SeedAssets.sync!/1`, a no-op for local storage, R2 in
       production) and raises if any asset fails so deploys never silently
       leave media missing.

  It logs a concise summary with no secrets.
  """
  @app :language_app

  require Logger

  alias LanguageApp.Content.{HskImport, SeedAssets, SeedManifest}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @doc """
  Migrates the database, incrementally syncs dictionary/seed stories, and
  uploads missing seed assets to object storage. Intended to run on boot in
  production before the app starts. Existing data (including users and
  progress) is preserved.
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

    asset_summary = SeedAssets.sync!()

    log_setup_summary(db_summaries, asset_summary)
    :ok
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

    Map.put(stats, :dictionary_imported, dictionary_imported)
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

  defp maybe_import_dictionary!(path, opts) do
    if Repo.aggregate(DictionaryEntry, :count) == 0 and
         Keyword.get(opts, :auto_import_hsk, true) do
      report = HskImport.import_file!(path)
      report.unique_entries
    else
      0
    end
  end

  defp log_setup_summary(db_summaries, asset_summary) do
    db = List.first(db_summaries) || %{}

    Logger.info(
      "Release setup complete: " <>
        "dictionary_imported=#{Map.get(db, :dictionary_imported, 0)} " <>
        "stories_restored=#{Map.get(db, :stories, 0)} " <>
        "stories_skipped=#{Map.get(db, :skipped, 0)} " <>
        "seed_assets_uploaded=#{asset_summary.uploaded} " <>
        "seed_assets_skipped=#{asset_summary.skipped}"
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
    # exists before `SeedAssets.sync!/1` issues R2 HEAD/PUT requests.
    Application.ensure_all_started(:req)
    Application.ensure_loaded(@app)
  end
end
