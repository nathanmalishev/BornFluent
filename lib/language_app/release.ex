defmodule LanguageApp.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :language_app

  alias LanguageApp.Content.{HskImport, SeedManifest}
  alias LanguageApp.Library.Story
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @doc """
  Migrates the database and seeds the dictionary/seed stories if the database
  is empty. Intended to run on boot in production before the app starts.
  """
  def setup do
    load_app()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          Ecto.Migrator.run(repo, :up, all: true)
          seed_if_empty!()
        end)
    end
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
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, fn _repo -> seed_if_empty!() end)
    end
  end

  defp seed_if_empty! do
    priv = :code.priv_dir(:language_app)

    if Repo.aggregate(DictionaryEntry, :count) == 0 do
      HskImport.import_file!(Path.join(priv, "data/hsk_words.json"))
    end

    if Repo.aggregate(Story, :count) == 0 do
      manifest = SeedManifest.load!(Path.join(priv, "repo/seed_data/stories.json"))
      SeedManifest.restore!(manifest)
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
