defmodule LanguageApp.Repo.Migrations.AddRepeatPauseSecondsToUserSettings do
  use Ecto.Migration

  def change do
    alter table(:user_settings) do
      add :repeat_pause_seconds, :float, null: false, default: 3.0
    end
  end
end
