defmodule LanguageApp.Repo.Migrations.DropUniqueVocabCategoryTombstonesIndex do
  use Ecto.Migration

  # The preceding migration owns the
  # `vocab_category_tombstones_user_id_name_changed_at_index` index. This
  # migration only removes the legacy unique index that existed in databases
  # created before tombstones became append-only, so its reverse is a no-op:
  # rolling back leaves exactly the schema the preceding migration creates.
  def up do
    drop_if_exists unique_index(:vocab_category_tombstones, [:user_id, :name],
                     name: :vocab_category_tombstones_user_id_name_index
                   )
  end

  def down do
    :ok
  end
end
