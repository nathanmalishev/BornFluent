defmodule LanguageApp.Repo.Migrations.MigrateVocabCategoriesToTags do
  use Ecto.Migration

  def up do
    create table(:vocab_tags) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:vocab_tags, [:user_id, :name])
    create index(:vocab_tags, [:user_id])

    execute("""
    INSERT INTO vocab_tags (id, user_id, name, inserted_at, updated_at)
    SELECT id, user_id, name, inserted_at, updated_at
    FROM vocab_categories
    """)

    create table(:vocab_word_tags) do
      add :user_word_progress_id, references(:user_word_progress, on_delete: :delete_all),
        null: false

      add :tag_id, references(:vocab_tags, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:vocab_word_tags, [:user_word_progress_id, :tag_id])
    create index(:vocab_word_tags, [:tag_id])

    execute("""
    INSERT INTO vocab_word_tags (user_word_progress_id, tag_id, inserted_at, updated_at)
    SELECT id, category_id, inserted_at, updated_at
    FROM user_word_progress
    WHERE category_id IS NOT NULL
    """)

    create table(:vocab_tag_tombstones) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :replacement_tag_id, references(:vocab_tags, on_delete: :nilify_all)
      add :changed_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:vocab_tag_tombstones, [:user_id, :name, :changed_at])

    execute("""
    INSERT INTO vocab_tag_tombstones
      (id, user_id, name, replacement_tag_id, changed_at, inserted_at, updated_at)
    SELECT id, user_id, name, replacement_category_id, changed_at, inserted_at, updated_at
    FROM vocab_category_tombstones
    """)

    drop_if_exists index(:user_word_progress, [:category_id])

    alter table(:user_word_progress) do
      remove :category_id
    end

    execute("""
    UPDATE sqlite_sequence
    SET seq = MAX(
      seq,
      COALESCE((SELECT seq FROM sqlite_sequence WHERE name = 'vocab_categories'), 0)
    )
    WHERE name = 'vocab_tags'
    """)

    execute("""
    INSERT INTO sqlite_sequence (name, seq)
    SELECT 'vocab_tags', seq FROM sqlite_sequence
    WHERE name = 'vocab_categories'
      AND NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'vocab_tags')
    """)

    drop table(:vocab_category_tombstones)
    drop table(:vocab_categories)
  end

  def down do
    create table(:vocab_categories) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:vocab_categories, [:user_id, :name])
    create index(:vocab_categories, [:user_id])

    execute("""
    INSERT INTO vocab_categories (id, user_id, name, inserted_at, updated_at)
    SELECT id, user_id, name, inserted_at, updated_at
    FROM vocab_tags
    """)

    create table(:vocab_category_tombstones) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :replacement_category_id, references(:vocab_categories, on_delete: :nilify_all)
      add :changed_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:vocab_category_tombstones, [:user_id, :name, :changed_at])

    execute("""
    INSERT INTO vocab_category_tombstones
      (id, user_id, name, replacement_category_id, changed_at, inserted_at, updated_at)
    SELECT id, user_id, name, replacement_tag_id, changed_at, inserted_at, updated_at
    FROM vocab_tag_tombstones
    """)

    alter table(:user_word_progress) do
      add :category_id, references(:vocab_categories, on_delete: :nilify_all)
    end

    create index(:user_word_progress, [:category_id])

    execute("""
    UPDATE user_word_progress
    SET category_id = (
      SELECT tag_id
      FROM vocab_word_tags
      WHERE vocab_word_tags.user_word_progress_id = user_word_progress.id
      ORDER BY tag_id
      LIMIT 1
    )
    """)

    execute("""
    UPDATE sqlite_sequence
    SET seq = MAX(
      seq,
      COALESCE((SELECT seq FROM sqlite_sequence WHERE name = 'vocab_tags'), 0)
    )
    WHERE name = 'vocab_categories'
    """)

    execute("""
    INSERT INTO sqlite_sequence (name, seq)
    SELECT 'vocab_categories', seq FROM sqlite_sequence
    WHERE name = 'vocab_tags'
      AND NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'vocab_categories')
    """)

    drop table(:vocab_word_tags)
    drop table(:vocab_tag_tombstones)
    drop table(:vocab_tags)
  end
end
