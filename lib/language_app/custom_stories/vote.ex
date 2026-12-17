defmodule LanguageApp.CustomStories.Vote do
  @moduledoc """
  An upvote on a published community (custom) story.

  There is at most one vote per `(user_id, story_id)`; toggling is handled by
  `LanguageApp.CustomStories.toggle_upvote/2`. `user_id` and `story_id` are set
  programmatically by the context.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Library.Story

  @type t :: %__MODULE__{}

  schema "story_votes" do
    belongs_to :user, User
    belongs_to :story, Story

    timestamps(type: :utc_datetime)
  end

  @doc "Changeset for creating a story vote. IDs are set programmatically."
  def changeset(vote, attrs) do
    vote
    |> cast(attrs, [:user_id, :story_id])
    |> validate_required([:user_id, :story_id])
    |> unique_constraint(:user_id, name: :story_votes_user_id_story_id_index)
  end
end
