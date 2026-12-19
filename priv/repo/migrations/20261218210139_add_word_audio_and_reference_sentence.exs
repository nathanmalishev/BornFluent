defmodule LanguageApp.Repo.Migrations.AddWordAudioAndReferenceSentence do
  use Ecto.Migration

  def change do
    alter table(:dictionary_entries) do
      add :audio_url, :string
    end

    alter table(:user_word_progress) do
      add :reference_sentence_id, references(:sentences, on_delete: :nilify_all)
    end

    create index(:user_word_progress, [:reference_sentence_id])
  end
end
