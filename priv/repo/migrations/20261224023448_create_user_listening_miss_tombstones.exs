defmodule LanguageApp.Repo.Migrations.CreateUserListeningMissTombstones do
  use Ecto.Migration

  def change do
    create table(:user_listening_miss_tombstones) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :sentence_id, references(:sentences, on_delete: :delete_all), null: false
      add :cleared_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_listening_miss_tombstones, [:user_id, :sentence_id])
    create index(:user_listening_miss_tombstones, [:user_id, :cleared_at])
  end
end
