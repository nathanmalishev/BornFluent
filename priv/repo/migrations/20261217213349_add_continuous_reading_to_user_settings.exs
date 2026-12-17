defmodule LanguageApp.Repo.Migrations.AddContinuousReadingToUserSettings do
  use Ecto.Migration

  def change do
    alter table(:user_settings) do
      add :continuous_reading, :boolean, null: false, default: false
    end
  end
end
