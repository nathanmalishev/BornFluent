defmodule LanguageApp.Repo.Migrations.AddCreditsChargedToCustomStoryRequests do
  use Ecto.Migration

  def up do
    alter table(:custom_story_requests) do
      add :credits_charged, :integer, null: false, default: 0
    end

    # Requests created before per-word billing paid a flat one credit. Preserve
    # that already-deducted credit so settlement/refunds account for it instead
    # of treating legacy rows as unpaid.
    execute("UPDATE custom_story_requests SET credits_charged = 1")
  end

  def down do
    alter table(:custom_story_requests) do
      remove :credits_charged
    end
  end
end
