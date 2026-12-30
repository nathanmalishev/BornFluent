defmodule LanguageApp.Repo.Migrations.CreateCedictEntries do
  use Ecto.Migration

  def change do
    create table(:cedict_entries) do
      add :traditional, :string, null: false
      add :simplified, :string, null: false
      add :pinyin, :string, null: false, default: ""
      add :pinyin_numbered, :string, null: false
      add :definitions, :text, null: false, default: "[]"
    end

    create unique_index(:cedict_entries, [:traditional, :simplified, :pinyin_numbered])
    create index(:cedict_entries, [:simplified])
    create index(:cedict_entries, [:traditional])
  end
end
