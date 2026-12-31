defmodule LanguageApp.Vocabulary.WordTag do
  @moduledoc """
  Join row attaching a tag to a user's word-progress row.

  A word may carry zero or more tags; each `(user_word_progress_id, tag_id)`
  pair is unique.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Vocabulary.{Tag, UserWordProgress}

  @type t :: %__MODULE__{}

  schema "vocab_word_tags" do
    belongs_to :user_word_progress, UserWordProgress
    belongs_to :tag, Tag

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(word_tag, attrs) do
    word_tag
    |> cast(attrs, [:user_word_progress_id, :tag_id])
    |> validate_required([:user_word_progress_id, :tag_id])
    |> unique_constraint([:user_word_progress_id, :tag_id],
      name: :vocab_word_tags_user_word_progress_id_tag_id_index
    )
  end
end
