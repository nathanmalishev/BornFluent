defmodule LanguageApp.Repo.Migrations.AddLastLoginToUsers do
  use Ecto.Migration

  def up do
    alter table(:users) do
      add :last_login_at, :utc_datetime
    end

    # Backfill existing accounts from their most recent session token.
    execute """
    UPDATE users
    SET last_login_at = (
      SELECT MAX(inserted_at)
      FROM users_tokens
      WHERE users_tokens.user_id = users.id
        AND users_tokens.context = 'session'
    )
    WHERE last_login_at IS NULL
    """
  end

  def down do
    alter table(:users) do
      remove :last_login_at
    end
  end
end
