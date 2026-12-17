defmodule LanguageApp.Repo.Migrations.AddFormatToCustomStoryRequests do
  use Ecto.Migration

  def change do
    alter table(:custom_story_requests) do
      add :format, :string, null: false, default: "story"
    end
  end
end
