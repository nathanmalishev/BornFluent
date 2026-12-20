defmodule LanguageApp.Repo.Migrations.AddKnownStreakToUserWordProgress do
  use Ecto.Migration

  def change do
    alter table(:user_word_progress) do
      add :known_streak, :integer, null: false, default: 0
    end
  end
end
