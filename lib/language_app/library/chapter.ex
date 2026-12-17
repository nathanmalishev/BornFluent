defmodule LanguageApp.Library.Chapter do
  @moduledoc """
  A chapter belonging to a story.

  Chapters are ordered by `position` within a story; `(story_id, position)` is
  unique. `audio_url` stores a storage key (see `LanguageApp.Storage`), not a
  permanent public URL.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.{Sentence, Story}

  @type t :: %__MODULE__{}

  schema "chapters" do
    belongs_to :story, Story
    field :position, :integer
    field :title_zh, :string
    field :title_en, :string
    field :audio_url, :string
    field :audio_duration_ms, :integer

    has_many :sentences, Sentence

    timestamps(type: :utc_datetime)
  end

  @doc "Changeset for chapter content. `story_id` is set programmatically."
  def changeset(chapter, attrs) do
    chapter
    |> cast(attrs, [:position, :title_zh, :title_en, :audio_url, :audio_duration_ms])
    |> validate_required([:position])
    |> validate_number(:position, greater_than_or_equal_to: 0)
    |> validate_length(:title_zh, max: 200)
    |> validate_length(:title_en, max: 200)
    |> validate_number(:audio_duration_ms, greater_than_or_equal_to: 0)
    |> unique_constraint(:position, name: :chapters_story_id_position_index)
  end
end
