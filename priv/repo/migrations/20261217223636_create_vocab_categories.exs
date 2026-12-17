defmodule LanguageApp.Repo.Migrations.CreateVocabCategories do
  use Ecto.Migration

  def change do
    create table(:vocab_categories) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:vocab_categories, [:user_id, :name])
    create index(:vocab_categories, [:user_id])

    alter table(:user_word_progress) do
      add :category_id, references(:vocab_categories, on_delete: :nilify_all)
    end

    create index(:user_word_progress, [:category_id])
  end
end
