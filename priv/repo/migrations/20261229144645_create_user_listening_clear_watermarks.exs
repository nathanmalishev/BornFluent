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

    execute(
      """
      INSERT INTO user_listening_clear_watermarks
        (user_id, language_code, cleared_at, inserted_at, updated_at)
      SELECT user_id, 'zh', listening_cleared_at, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM user_sync_revisions
      WHERE listening_cleared_at IS NOT NULL
      """,
      "DELETE FROM user_listening_clear_watermarks"
    )
  end
end
