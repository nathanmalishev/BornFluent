defmodule LanguageApp.Vocabulary.DictionaryEntry do
  @moduledoc """
  A dictionary headword with pinyin, English definitions, and HSK grading.

  `definitions` is stored as JSON text and exposed as an Elixir list/map via
  `LanguageApp.Ecto.JSON`. A typical value is a list of gloss strings, e.g.
  `["to eat", "food"]`; maps are also accepted so upstream importers can keep
  structured senses.

  `audio_url` stores a storage object key for a standalone pronunciation clip
  of the word (resolved through `LanguageApp.Storage.signed_get_url/1`), not a
  public URL. It is nil until word audio has been generated.

  `definition_lookup_attempts` counts DeepSeek definition-lookup calls made for
  this entry. It is managed programmatically by `LanguageApp.Content.WordLookup`
  and is not cast through the changeset.

  Entries are unique on `[:simplified, :pinyin]` so polyphonic words can have
  separate entries with distinct pinyin.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Ecto.JSON

  @type t :: %__MODULE__{}

  schema "dictionary_entries" do
    field :language_code, :string, default: "zh"
    field :simplified, :string
    field :traditional, :string
    field :pinyin, :string, default: ""
    field :definitions, JSON, default: []
    field :hsk_level, :integer
    field :pos, :string
    field :frequency_rank, :integer
    field :audio_url, :string
    field :definition_lookup_attempts, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for creating or updating a dictionary entry.

  `hsk_level` is optional but when present must be an integer between 1 and 9
  (discrete HSK 3.0 levels, no grouped bands).
  """
  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [
      :language_code,
      :simplified,
      :traditional,
      :pinyin,
      :definitions,
      :hsk_level,
      :pos,
      :frequency_rank,
      :audio_url
    ])
    |> ensure_pinyin()
    |> validate_required([:simplified])
    |> validate_length(:simplified, min: 1, max: 16)
    |> validate_length(:traditional, max: 16)
    |> validate_length(:pinyin, max: 128)
    |> validate_length(:pos, max: 32)
    |> validate_number(:hsk_level, greater_than_or_equal_to: 1, less_than_or_equal_to: 9)
    |> validate_number(:frequency_rank, greater_than_or_equal_to: 1)
    |> validate_inclusion(:language_code, ~w(zh ru es fr))
    |> unique_constraint(:simplified,
      name: :dictionary_entries_language_code_simplified_pinyin_index
    )
  end

  defp ensure_pinyin(changeset) do
    if get_field(changeset, :pinyin) == nil do
      put_change(changeset, :pinyin, "")
    else
      changeset
    end
  end
end
