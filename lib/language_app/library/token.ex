defmodule LanguageApp.Library.Token do
  @moduledoc """
  A word/segmentation token within a sentence.

  `surface` is the raw text token; `dictionary_entry_id` links to the matching
  `LanguageApp.Vocabulary.DictionaryEntry` when known (nil for names/unknown
  tokens). `char_start`/`char_end` are character offsets in the sentence's
  `zh_text`; `start_ms`/`end_ms` are timing offsets for synchronized audio
  highlighting.

  Tokens are ordered by `position` within a sentence; `(sentence_id, position)`
  is unique.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.Sentence
  alias LanguageApp.Vocabulary.DictionaryEntry

  @type t :: %__MODULE__{}

  schema "tokens" do
    belongs_to :sentence, Sentence
    belongs_to :dictionary_entry, DictionaryEntry

    field :position, :integer
    field :surface, :string
    field :lemma, :string
    field :pinyin, :string
    field :hsk_level, :integer
    field :char_start, :integer
    field :char_end, :integer
    field :start_ms, :integer
    field :end_ms, :integer
  end

  @doc "Changeset for token content. `sentence_id` is set programmatically."
  def changeset(token, attrs) do
    token
    |> cast(attrs, [
      :position,
      :surface,
      :lemma,
      :dictionary_entry_id,
      :pinyin,
      :hsk_level,
      :char_start,
      :char_end,
      :start_ms,
      :end_ms
    ])
    |> validate_required([:position, :surface])
    |> validate_number(:position, greater_than_or_equal_to: 0)
    |> validate_number(:hsk_level, greater_than_or_equal_to: 1, less_than_or_equal_to: 9)
    |> validate_number(:char_start, greater_than_or_equal_to: 0)
    |> validate_number(:char_end, greater_than_or_equal_to: 0)
    |> validate_number(:start_ms, greater_than_or_equal_to: 0)
    |> validate_number(:end_ms, greater_than_or_equal_to: 0)
    |> unique_constraint(:position, name: :tokens_sentence_id_position_index)
  end
end
