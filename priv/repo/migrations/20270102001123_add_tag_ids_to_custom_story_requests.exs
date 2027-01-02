defmodule LanguageApp.Repo.Migrations.AddTagIdsToCustomStoryRequests do
  use Ecto.Migration

  def change do
    alter table(:custom_story_requests) do
      add :tag_ids, :text, null: false, default: "[]"
    end
  end
end
