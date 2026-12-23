defmodule LanguageApp.Repo.Migrations.CreateUserListeningMisses do
  use Ecto.Migration

  def change do
    create table(:user_listening_misses) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :sentence_id, references(:sentences, on_delete: :delete_all), null: false
      add :miss_count, :integer, null: false, default: 1
      add :last_score, :integer
      add :last_missed_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_listening_misses, [:user_id, :sentence_id])
    create index(:user_listening_misses, [:user_id, :last_missed_at])
  end
end
