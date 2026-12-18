defmodule LanguageApp.Repo.Migrations.AddEnglishAudioUrlToSentences do
  use Ecto.Migration

  def change do
    alter table(:sentences) do
      add :english_audio_url, :string
    end
  end
end
