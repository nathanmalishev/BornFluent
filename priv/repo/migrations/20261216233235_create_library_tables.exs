defmodule LanguageApp.Repo.Migrations.CreateLibraryTables do
  use Ecto.Migration

  def change do
    create table(:stories) do
      add :title_zh, :string, null: false
      add :title_en, :string
      add :description, :text
      add :hsk_level, :integer, null: false
      add :cover_image_url, :string
      add :status, :string, null: false, default: "draft"
      add :source, :string, null: false, default: "seed"
      add :verification_status, :string, null: false, default: "pending"
      add :verification_notes, :text
      add :verified_at, :utc_datetime
      add :published_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:stories, [:hsk_level])
    create index(:stories, [:status])
    create index(:stories, [:hsk_level, :status])

    create table(:chapters) do
      add :story_id, references(:stories, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :title_zh, :string
      add :title_en, :string
      add :audio_url, :string
      add :audio_duration_ms, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:chapters, [:story_id, :position])

    create table(:sentences) do
      add :chapter_id, references(:chapters, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :zh_text, :text
      add :pinyin, :text
      add :en_text, :text
      add :audio_url, :string
      add :audio_start_ms, :integer
      add :audio_end_ms, :integer

      timestamps(type: :utc_datetime)
    end

    create unique_index(:sentences, [:chapter_id, :position])

    create table(:tokens) do
      add :sentence_id, references(:sentences, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :surface, :string, null: false
      add :dictionary_entry_id, references(:dictionary_entries, on_delete: :nilify_all)
      add :pinyin, :string
      add :hsk_level, :integer
      add :char_start, :integer
      add :char_end, :integer
      add :start_ms, :integer
      add :end_ms, :integer
    end

    create unique_index(:tokens, [:sentence_id, :position])
    create index(:tokens, [:sentence_id])
    create index(:tokens, [:dictionary_entry_id])
  end
end
