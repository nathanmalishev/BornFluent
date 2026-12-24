defmodule LanguageApp.Repo.Migrations.AddClientUpdatedAtToProgress do
  use Ecto.Migration

  def change do
    alter table(:user_word_progress) do
      add :client_updated_at, :utc_datetime
    end

    alter table(:user_story_progress) do
      add :client_updated_at, :utc_datetime
    end
  end
end
