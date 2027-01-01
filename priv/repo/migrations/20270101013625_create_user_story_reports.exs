defmodule LanguageApp.Repo.Migrations.CreateUserStoryReports do
  use Ecto.Migration

  def change do
    create table(:user_story_reports) do
      add :reporter_id, references(:users, on_delete: :delete_all), null: false
      add :story_id, references(:stories, on_delete: :delete_all), null: false
      add :reason, :string, null: false
      add :details, :text
      add :status, :string, null: false, default: "open"
      add :reviewed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:user_story_reports, [:story_id, :inserted_at])
    create index(:user_story_reports, [:reporter_id])
    create index(:user_story_reports, [:status])
  end
end
