defmodule LanguageApp.Repo.Migrations.AddStoryKindAndPromptToCustomStoryRequests do
  use Ecto.Migration

  def change do
    alter table(:custom_story_requests) do
      add :kind, :string, null: false, default: "word_list"
      add :prompt, :text
    end
  end
end
