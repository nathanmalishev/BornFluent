defmodule LanguageApp.Repo.Migrations.DefaultContinuousReadingTrue do
  use Ecto.Migration

  # SQLite cannot ALTER COLUMN defaults in place. The application schema and
  # changeset defaults now use `true`; this backfills existing persisted rows.
  def up do
    execute "UPDATE user_settings SET continuous_reading = 1"
  end

  def down do
    :ok
  end
end
