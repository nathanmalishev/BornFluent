defmodule LanguageApp.Repo.Migrations.DropUniqueVocabCategoryTombstonesIndex do
  use Ecto.Migration

  def change do
    drop_if_exists unique_index(:vocab_category_tombstones, [:user_id, :name],
                     name: :vocab_category_tombstones_user_id_name_index
                   )

    execute(
      """
      CREATE INDEX IF NOT EXISTS vocab_category_tombstones_user_id_name_changed_at_index
      ON vocab_category_tombstones (user_id, name, changed_at)
      """,
      "DROP INDEX IF EXISTS vocab_category_tombstones_user_id_name_changed_at_index"
    )
  end
end
