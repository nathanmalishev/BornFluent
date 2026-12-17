defmodule LanguageApp.Repo.Migrations.AddTitleToCustomStoryRequests do
  use Ecto.Migration

  def change do
    alter table(:custom_story_requests) do
      add :title, :string
    end
  end
end
