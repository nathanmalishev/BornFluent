defmodule LanguageApp.Library.UserStoryProgress do
  @moduledoc """
  Per-user reading progress for a story.

  There is at most one row per `(user_id, story_id)`. `chapter_id` and
  `sentence_id` point at the last read position (both nullable). `percent_complete`
  is a float from 0.0 to 100.0.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.{Chapter, Sentence, Story}

  @type t :: %__MODULE__{}

  schema "user_story_progress" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :story, Story
    belongs_to :chapter, Chapter
    belongs_to :sentence, Sentence

    field :percent_complete, :float, default: 0.0
    field :completed_at, :utc_datetime
    field :last_read_at, :utc_datetime
    field :client_updated_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for reading progress. `user_id` and `story_id` are set
  programmatically by `LanguageApp.Library`.
  """
  def changeset(progress, attrs) do
    progress
    |> cast(attrs, [
      :chapter_id,
      :sentence_id,
      :percent_complete,
      :completed_at,
      :last_read_at,
      :client_updated_at
    ])
    |> validate_number(:percent_complete,
      greater_than_or_equal_to: 0.0,
      less_than_or_equal_to: 100.0
    )
    |> unique_constraint(:story_id, name: :user_story_progress_user_id_story_id_index)
  end
end
