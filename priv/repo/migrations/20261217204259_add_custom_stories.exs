defmodule LanguageApp.Repo.Migrations.AddCustomStories do
  use Ecto.Migration

  def change do
    alter table(:stories) do
      add :author_id, references(:users, on_delete: :nilify_all)
    end

    create index(:stories, [:author_id])
    create index(:stories, [:source, :status, :published_at])

    create table(:custom_story_requests) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :story_id, references(:stories, on_delete: :nilify_all)
      add :hsk_level, :integer, null: false
      add :vocab_preference, :string, null: false, default: "level"
      add :voice, :string
      add :word_list, :text, null: false, default: "[]"
      add :status, :string, null: false, default: "queued"
      add :error, :text

      timestamps(type: :utc_datetime)
    end

    create index(:custom_story_requests, [:user_id])
    create index(:custom_story_requests, [:status])
    create index(:custom_story_requests, [:story_id])
  end
end
