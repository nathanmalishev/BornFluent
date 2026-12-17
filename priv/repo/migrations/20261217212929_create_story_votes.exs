defmodule LanguageApp.Repo.Migrations.CreateStoryVotes do
  use Ecto.Migration

  def change do
    create table(:story_votes) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :story_id, references(:stories, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:story_votes, [:user_id, :story_id])
    create index(:story_votes, [:story_id])
  end
end
