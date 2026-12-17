defmodule LanguageApp.Repo.Migrations.AddStoryCastAndSentenceSpeaker do
  use Ecto.Migration

  def change do
    alter table(:stories) do
      add :cast, :map
    end

    alter table(:sentences) do
      add :speaker, :string, null: false, default: "narrator"
    end
  end
end
