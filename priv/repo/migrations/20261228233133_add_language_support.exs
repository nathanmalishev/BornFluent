defmodule LanguageApp.Repo.Migrations.AddLanguageSupport do
  use Ecto.Migration

  def change do
    alter table(:stories) do
      add :language_code, :string, null: false, default: "zh"
    end

    create index(:stories, [:language_code])
    create index(:stories, [:language_code, :hsk_level])
    create index(:stories, [:language_code, :status])

    alter table(:dictionary_entries) do
      add :language_code, :string, null: false, default: "zh"
    end

    drop_if_exists unique_index(:dictionary_entries, [:simplified, :pinyin])

    create unique_index(:dictionary_entries, [:language_code, :simplified, :pinyin],
             name: :dictionary_entries_language_simplified_pinyin_index
           )

    create index(:dictionary_entries, [:language_code, :hsk_level])

    alter table(:custom_story_requests) do
      add :language_code, :string, null: false, default: "zh"
    end

    create index(:custom_story_requests, [:language_code])

    alter table(:user_settings) do
      add :default_language, :string, null: false, default: "zh"
    end

    alter table(:tokens) do
      add :lemma, :string
    end

    create table(:dictionary_forms) do
      add :language_code, :string, null: false, default: "ru"

      add :dictionary_entry_id, references(:dictionary_entries, on_delete: :delete_all),
        null: false

      add :surface, :string, null: false
      add :normalized, :string, null: false
      add :reading, :string
      add :stress_index, :integer

      timestamps(type: :utc_datetime)
    end

    create index(:dictionary_forms, [:dictionary_entry_id])

    create unique_index(:dictionary_forms, [:language_code, :normalized, :dictionary_entry_id],
             name: :dictionary_forms_language_normalized_entry_index
           )
  end
end
