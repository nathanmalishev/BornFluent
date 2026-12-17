defmodule LanguageApp.Repo.Migrations.CreateVocabularyTables do
  use Ecto.Migration

  def change do
    create table(:dictionary_entries) do
      add :simplified, :string, null: false
      add :traditional, :string
      add :pinyin, :string, null: false, default: ""
      add :definitions, :text, null: false, default: "[]"
      add :hsk_level, :integer
      add :pos, :string
      add :frequency_rank, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:dictionary_entries, [:simplified, :pinyin])
    create index(:dictionary_entries, [:simplified])
    create index(:dictionary_entries, [:hsk_level])
    create index(:dictionary_entries, [:frequency_rank])
  end
end
