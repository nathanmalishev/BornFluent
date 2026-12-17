defmodule LanguageApp.Repo.Migrations.AddFlashcardModeToUserSettings do
  use Ecto.Migration

  def change do
    alter table(:user_settings) do
      add :flashcard_mode, :string, null: false, default: "read"
    end
  end
end
