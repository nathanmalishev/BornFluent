defmodule LanguageApp.Repo.Migrations.CreateUserProgressAndSettings do
  use Ecto.Migration

  def change do
    create table(:user_word_progress) do
      add :user_id, references(:users, on_delete: :delete_all), null: false

      add :dictionary_entry_id, references(:dictionary_entries, on_delete: :delete_all),
        null: false

      add :status, :string, null: false, default: "new"
      add :due_at, :utc_datetime
      add :interval_days, :float, null: false, default: 0.0
      add :ease_factor, :float, null: false, default: 2.5
      add :reps, :integer, null: false, default: 0
      add :lapses, :integer, null: false, default: 0
      add :last_reviewed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_word_progress, [:user_id, :dictionary_entry_id])
    create index(:user_word_progress, [:user_id])
    create index(:user_word_progress, [:user_id, :due_at])
    create index(:user_word_progress, [:user_id, :status])

    create table(:user_story_progress) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :story_id, references(:stories, on_delete: :delete_all), null: false
      add :chapter_id, references(:chapters, on_delete: :nilify_all)
      add :sentence_id, references(:sentences, on_delete: :nilify_all)
      add :percent_complete, :float, null: false, default: 0.0
      add :completed_at, :utc_datetime
      add :last_read_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_story_progress, [:user_id, :story_id])
    create index(:user_story_progress, [:user_id])
    create index(:user_story_progress, [:story_id])

    create table(:user_settings) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :pinyin_mode, :string, null: false, default: "smart"
      add :show_english, :boolean, null: false, default: false
      add :tone_colors, :boolean, null: false, default: true
      add :theme, :string, null: false, default: "dark"
      add :font_size, :string, null: false, default: "medium"
      add :playback_speed, :float, null: false, default: 1.0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_settings, [:user_id])
  end
end
