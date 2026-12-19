defmodule LanguageApp.Practice.ReferenceContour do
  @moduledoc """
  Cached practice reference asset metadata for a word or sentence target.

  `target_kind` is `"word"` or `"sentence"` and `target_key` identifies the
  content row (e.g. `"dictionary_entry:123"` or `"sentence:456"`). The row
  caches canonical syllable targets, optional pinyin/voice/audio metadata and an
  optional precomputed F0 contour. `syllables` and `contour` are JSON columns.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Ecto.JSON

  @target_kinds ~w(word sentence)

  @cast_fields [
    :target_kind,
    :target_key,
    :text,
    :pinyin_numeric,
    :voice,
    :audio_storage_key,
    :duration_ms,
    :syllables,
    :contour
  ]

  @type t :: %__MODULE__{}

  schema "practice_reference_contours" do
    field :target_kind, :string
    field :target_key, :string
    field :text, :string
    field :pinyin_numeric, :string
    field :voice, :string
    field :audio_storage_key, :string
    field :duration_ms, :integer
    field :syllables, JSON, default: []
    field :contour, JSON

    timestamps(type: :utc_datetime)
  end

  @doc "Allowed target kinds."
  def target_kinds, do: @target_kinds

  @doc "Changeset for creating or updating a reference contour row."
  def changeset(reference_contour, attrs) do
    reference_contour
    |> cast(attrs, @cast_fields)
    |> validate_required([:target_kind, :target_key, :text])
    |> validate_inclusion(:target_kind, @target_kinds)
    |> validate_length(:target_key, min: 1, max: 200)
    |> validate_number(:duration_ms, greater_than_or_equal_to: 0)
    |> unique_constraint(:target_key,
      name: :practice_reference_contours_target_kind_target_key_index
    )
  end
end
