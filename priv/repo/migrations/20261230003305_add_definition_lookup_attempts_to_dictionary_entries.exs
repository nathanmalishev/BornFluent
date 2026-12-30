defmodule LanguageApp.Repo.Migrations.AddDefinitionLookupAttemptsToDictionaryEntries do
  use Ecto.Migration

  def change do
    alter table(:dictionary_entries) do
      add :definition_lookup_attempts, :integer, null: false, default: 0
    end
  end
end
