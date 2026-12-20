defmodule LanguageApp.Repo.Migrations.DefaultContinuousReadingTrue do
  use Ecto.Migration

  # The application schema and changeset defaults now use `true` for users
  # without a persisted settings row. Existing rows may contain an explicit
  # opt-out (`continuous_reading = false`), so this migration intentionally
  # preserves persisted preferences instead of overwriting them.
  def up do
    :ok
  end

  def down do
    :ok
  end
end
