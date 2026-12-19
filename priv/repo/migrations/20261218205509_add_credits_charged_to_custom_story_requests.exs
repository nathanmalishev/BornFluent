defmodule LanguageApp.Repo.Migrations.AddCreditsChargedToCustomStoryRequests do
  use Ecto.Migration

  def change do
    alter table(:custom_story_requests) do
      add :credits_charged, :integer, null: false, default: 0
    end
  end
end
