defmodule LanguageApp.Repo.Migrations.AddMaxStoryTokensToCustomStoryRequests do
  use Ecto.Migration

  def change do
    alter table(:custom_story_requests) do
      add :max_story_tokens, :integer, null: false, default: 200
    end
  end
end
