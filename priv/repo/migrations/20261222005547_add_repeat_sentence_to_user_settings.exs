defmodule LanguageApp.Repo.Migrations.AddRepeatSentenceToUserSettings do
  use Ecto.Migration

  def change do
    alter table(:user_settings) do
      add :repeat_sentence, :boolean, null: false, default: false
    end
  end
end
