defmodule LanguageApp.Vocabulary.CedictEntry do
  @moduledoc """
  A full CC-CEDICT dictionary entry imported from
  `priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz`.

  This table is separate from `dictionary_entries` (HSK vocabulary) and is
  used as a free local fallback before calling DeepSeek for words that are not
  in the HSK dataset. `pinyin` is tone-marked for display; `pinyin_numbered`
  preserves the original CC-CEDICT reading so proper-noun capitalization and
  distinct readings remain unique.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Ecto.JSON

  @type t :: %__MODULE__{}

  schema "cedict_entries" do
    field :traditional, :string
    field :simplified, :string
    field :pinyin, :string, default: ""
    field :pinyin_numbered, :string
    field :definitions, JSON, default: []
  end

  @doc "Changeset for importing or validating a CC-CEDICT row."
  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [:traditional, :simplified, :pinyin, :pinyin_numbered, :definitions])
    |> validate_required([:traditional, :simplified, :pinyin_numbered])
  end
end
