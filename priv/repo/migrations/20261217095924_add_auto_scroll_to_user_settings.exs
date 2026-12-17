defmodule LanguageApp.Repo.Migrations.AddAutoScrollToUserSettings do
  use Ecto.Migration

  def change do
    alter table(:user_settings) do
      add :auto_scroll, :boolean, null: false, default: true
    end
  end
end
