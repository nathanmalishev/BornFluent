defmodule LanguageApp.Repo.Migrations.CreatePracticeTables do
  use Ecto.Migration

  def change do
    create table(:practice_attempts) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :dictionary_entry_id, references(:dictionary_entries, on_delete: :nilify_all)
      add :sentence_id, references(:sentences, on_delete: :nilify_all)

      add :text, :text
      add :pinyin, :text
      add :task, :string
      add :provider, :string, null: false, default: "toneperfect"
      add :provider_request_id, :string
      add :model_version, :string
      add :engine_route, :string
      add :idempotency_key, :string
      add :is_test, :boolean, null: false, default: false
      add :assessable, :boolean
      add :reason, :string
      add :warnings, :text, null: false, default: "[]"
      add :scores, :text, null: false, default: "{}"
      add :duration_ms, :integer
      add :credits, :integer
      add :latency_ms, :integer
      add :raw_result, :text, null: false, default: "{}"
      add :actual_contour, :text

      timestamps(type: :utc_datetime)
    end

    create index(:practice_attempts, [:user_id, :inserted_at])
    create index(:practice_attempts, [:kind, :dictionary_entry_id])
    create index(:practice_attempts, [:kind, :sentence_id])

    create table(:practice_syllable_results) do
      add :attempt_id, references(:practice_attempts, on_delete: :delete_all), null: false
      add :index, :integer, null: false
      add :hanzi, :string
      add :citation_pinyin, :string
      add :surface_pinyin, :string
      add :expected_tone, :integer
      add :heard_tone, :integer
      add :accept_set, :text, null: false, default: "[]"
      add :rule_fired, :string
      add :tone_score, :float
      add :tone_decision, :string
      add :tone_confidence, :string
      add :alternatives, :text, null: false, default: "[]"
      add :initial_expected, :string
      add :initial_heard, :string
      add :initial_score, :float
      add :initial_decision, :string
      add :final_expected, :string
      add :final_heard, :string
      add :final_score, :float
      add :final_decision, :string
      add :policy_outcome, :string
      add :start_ms, :integer
      add :end_ms, :integer
    end

    create unique_index(:practice_syllable_results, [:attempt_id, :index])

    create table(:practice_reference_contours) do
      add :target_kind, :string, null: false
      add :target_key, :string, null: false
      add :text, :text
      add :pinyin_numeric, :text
      add :voice, :string
      add :audio_storage_key, :string
      add :duration_ms, :integer
      add :syllables, :text, null: false, default: "[]"
      add :contour, :text

      timestamps(type: :utc_datetime)
    end

    create unique_index(:practice_reference_contours, [:target_kind, :target_key])
  end
end
