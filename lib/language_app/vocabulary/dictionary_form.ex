defmodule LanguageApp.Vocabulary.DictionaryForm do
  @moduledoc """
  Inflected/normalized surface form of a dictionary entry.

  Used by the Russian tokenizer to resolve inflected surface forms (e.g.
  `люди` → `человек` / `гулял` → `гулять`) to their dictionary entry at
  runtime without a Python dependency.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Vocabulary.DictionaryEntry

  @type t :: %__MODULE__{}

  schema "dictionary_forms" do
    belongs_to :dictionary_entry, DictionaryEntry

    field :language_code, :string, default: "ru"
    field :surface, :string
    field :normalized, :string
    field :reading, :string
    field :stress_index, :integer

    timestamps(type: :utc_datetime)
  end

  def changeset(form, attrs) do
    form
    |> cast(attrs, [
      :dictionary_entry_id,
      :language_code,
      :surface,
      :normalized,
      :reading,
      :stress_index
    ])
    |> validate_required([:dictionary_entry_id, :surface])
    |> validate_length(:surface, min: 1, max: 128)
    |> validate_number(:stress_index, greater_than_or_equal_to: 0)
    |> unique_constraint(:surface, name: :dictionary_forms_language_normalized_entry_index)
  end
end
