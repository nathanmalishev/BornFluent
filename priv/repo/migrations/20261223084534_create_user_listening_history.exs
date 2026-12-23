defmodule LanguageApp.Repo.Migrations.CreateUserListeningHistory do
  use Ecto.Migration

  def change do
    create table(:user_listening_history) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :sentence_id, references(:sentences, on_delete: :delete_all), null: false
      add :last_listened_at, :utc_datetime, null: false
      add :attempt_count, :integer, null: false, default: 1

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_listening_history, [:user_id, :sentence_id])
    create index(:user_listening_history, [:user_id, :last_listened_at])
  end
end
