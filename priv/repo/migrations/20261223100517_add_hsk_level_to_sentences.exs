defmodule LanguageApp.Repo.Migrations.AddHskLevelToSentences do
  use Ecto.Migration

  def up do
    alter table(:sentences) do
      add :hsk_level, :integer
    end

    execute("""
    UPDATE sentences
    SET hsk_level = COALESCE(
      (
        SELECT MAX(tokens.hsk_level)
        FROM tokens
        WHERE tokens.sentence_id = sentences.id
      ),
      (
        SELECT stories.hsk_level
        FROM chapters
        JOIN stories ON stories.id = chapters.story_id
        WHERE chapters.id = sentences.chapter_id
      )
    )
    """)

    create index(:sentences, [:hsk_level])
  end

  def down do
    drop index(:sentences, [:hsk_level])

    alter table(:sentences) do
      remove :hsk_level
    end
  end
end
