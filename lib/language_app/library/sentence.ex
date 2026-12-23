defmodule LanguageApp.Library.Sentence do
  @moduledoc """
  A sentence within a chapter.

  Sentences are ordered by `position` within a chapter; `(chapter_id, position)`
  is unique. `speaker` is `"narrator"` or one of the story's cast role labels
  (e.g. `"妈妈"`), used to pick a consistent voice per character.
  `audio_start_ms`/`audio_end_ms` are offsets within the chapter
  audio (or clip timings) used by the reader's synchronized highlighting.

  `audio_url` stores a storage object key (resolve it with
  `LanguageApp.Storage.signed_get_url/2` before rendering), not a permanent
  public URL. `english_audio_url` is an optional storage key for the sentence's
  English narration clip.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.{Chapter, Token}

  @type t :: %__MODULE__{}

  schema "sentences" do
    belongs_to :chapter, Chapter
    field :position, :integer
    field :hsk_level, :integer
    field :zh_text, :string
    field :pinyin, :string
    field :en_text, :string
    field :speaker, :string, default: "narrator"
    field :audio_url, :string
    field :english_audio_url, :string
    field :audio_start_ms, :integer
    field :audio_end_ms, :integer

    has_many :tokens, Token

    timestamps(type: :utc_datetime)
  end

  @doc "Changeset for sentence content. `chapter_id` is set programmatically."
  def changeset(sentence, attrs) do
    sentence
    |> cast(attrs, [
      :position,
      :hsk_level,
      :zh_text,
      :pinyin,
      :en_text,
      :speaker,
      :audio_url,
      :english_audio_url,
      :audio_start_ms,
      :audio_end_ms
    ])
    |> validate_required([:position])
    |> validate_length(:speaker, max: 50)
    |> validate_number(:position, greater_than_or_equal_to: 0)
    |> validate_number(:hsk_level, greater_than_or_equal_to: 1, less_than_or_equal_to: 9)
    |> validate_number(:audio_start_ms, greater_than_or_equal_to: 0)
    |> validate_number(:audio_end_ms, greater_than_or_equal_to: 0)
    |> validate_audio_range()
    |> unique_constraint(:position, name: :sentences_chapter_id_position_index)
  end

  defp validate_audio_range(changeset) do
    start_ms = get_field(changeset, :audio_start_ms)
    end_ms = get_field(changeset, :audio_end_ms)

    if is_integer(start_ms) and is_integer(end_ms) and end_ms < start_ms do
      add_error(changeset, :audio_end_ms, "must be greater than or equal to audio_start_ms")
    else
      changeset
    end
  end
end
