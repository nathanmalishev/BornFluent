defmodule LanguageApp.Vocabulary.UserWordProgress do
  @moduledoc """
  Per-user vocabulary state for a dictionary entry.

  `status` is one of `"new"`, `"saved"`, `"learning"`, `"known"`,
  `"needs_practice"`.
  SRS scheduling fields (`due_at`, `interval_days`, `ease_factor`, `reps`,
  `lapses`, `last_reviewed_at`) are managed by `LanguageApp.Vocabulary.SRS` and
  `LanguageApp.Vocabulary.update_srs/3`.

  `reference_sentence_id` records the sentence where the learner encountered
  the word (for example when marking a token in the reader), so flashcards can
  replay that sentence. Words imported without a sentence leave it nil.

  There is at most one row per `(user_id, dictionary_entry_id)`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.Sentence
  alias LanguageApp.Vocabulary.{DictionaryEntry, WordTag}

  @statuses ~w(new saved learning known needs_practice)

  @type status :: String.t()
  @type t :: %__MODULE__{}

  schema "user_word_progress" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :dictionary_entry, DictionaryEntry
    belongs_to :reference_sentence, Sentence

    has_many :word_tags, WordTag, foreign_key: :user_word_progress_id, on_delete: :delete_all
    has_many :tags, through: [:word_tags, :tag]

    field :status, :string, default: "new"
    field :due_at, :utc_datetime
    field :interval_days, :float, default: 0.0
    field :ease_factor, :float, default: 2.5
    field :reps, :integer, default: 0
    field :lapses, :integer, default: 0
    field :known_streak, :integer, default: 0
    field :last_reviewed_at, :utc_datetime
    field :client_updated_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc "Returns the allowed progress statuses."
  def statuses, do: @statuses

  @doc """
  Changeset for mutable progress/SRS fields.

  `user_id` and `dictionary_entry_id` are set programmatically by the context
  and are intentionally not castable.
  """
  def changeset(progress, attrs) do
    progress
    |> cast(attrs, [
      :status,
      :due_at,
      :interval_days,
      :ease_factor,
      :reps,
      :lapses,
      :known_streak,
      :last_reviewed_at,
      :reference_sentence_id,
      :client_updated_at
    ])
    |> validate_required([:status, :interval_days, :ease_factor, :reps, :lapses, :known_streak])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:interval_days, greater_than_or_equal_to: 0.0)
    |> validate_number(:ease_factor, greater_than_or_equal_to: 1.3, less_than_or_equal_to: 3.0)
    |> validate_number(:reps, greater_than_or_equal_to: 0)
    |> validate_number(:lapses, greater_than_or_equal_to: 0)
    |> validate_number(:known_streak, greater_than_or_equal_to: 0)
    |> unique_constraint(:dictionary_entry_id,
      name: :user_word_progress_user_id_dictionary_entry_id_index
    )
  end
end
