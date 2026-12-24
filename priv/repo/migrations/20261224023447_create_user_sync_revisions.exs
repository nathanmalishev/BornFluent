defmodule LanguageApp.Repo.Migrations.CreateUserSyncRevisions do
  use Ecto.Migration

  def change do
    create table(:user_sync_revisions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :revision, :integer, null: false, default: 0
      add :listening_cleared_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_sync_revisions, [:user_id])
  end
end
