defmodule LanguageApp.Repo.Migrations.CreateVocabCategoryTombstones do
  use Ecto.Migration

  def change do
    create table(:vocab_category_tombstones) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :replacement_category_id, references(:vocab_categories, on_delete: :nilify_all)
      add :changed_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:vocab_category_tombstones, [:user_id, :name])
    create index(:vocab_category_tombstones, [:user_id])
  end
end
