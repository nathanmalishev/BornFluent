defmodule LanguageApp.Repo.Migrations.CreateUserListeningClearWatermarks do
  use Ecto.Migration

  def change do
    create table(:user_listening_clear_watermarks) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :language_code, :string, null: false, default: "zh"
      add :cleared_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:user_listening_clear_watermarks, [:user_id, :language_code])
  end
end
