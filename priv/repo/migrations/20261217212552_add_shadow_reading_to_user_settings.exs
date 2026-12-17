defmodule LanguageApp.Repo.Migrations.AddShadowReadingToUserSettings do
  use Ecto.Migration

  def change do
    alter table(:user_settings) do
      add :shadow_reading, :boolean, null: false, default: false
      add :shadow_pause_seconds, :float, null: false, default: 3.0
    end
  end
end
