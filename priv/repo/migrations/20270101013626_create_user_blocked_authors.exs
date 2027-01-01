defmodule LanguageApp.Repo.Migrations.CreateUserBlockedAuthors do
  use Ecto.Migration

  def change do
    create table(:user_blocked_authors) do
      add :blocker_id, references(:users, on_delete: :delete_all), null: false
      add :blocked_username, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_blocked_authors, [:blocker_id, :blocked_username])
    create index(:user_blocked_authors, [:blocker_id])
  end
end
