defmodule LanguageApp.Library.UserListeningHistory do
  @moduledoc """
  Tracks the last time a learner heard/answered each listening-game sentence so
  new games prefer unseen sentences and then the least recently practiced ones.

  There is at most one row per `(user_id, sentence_id)`. Recording a result
  updates `last_listened_at` and increments `attempt_count`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.Sentence

  @type t :: %__MODULE__{}

  schema "user_listening_history" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :sentence, Sentence

    field :last_listened_at, :utc_datetime
    field :attempt_count, :integer, default: 1

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for mutable history metadata. `user_id` and `sentence_id` are set
  programmatically by `LanguageApp.Library.ListeningHistory`.
  """
  def changeset(history, attrs) do
    history
    |> cast(attrs, [:last_listened_at, :attempt_count])
    |> validate_required([:last_listened_at, :attempt_count])
    |> validate_number(:attempt_count, greater_than_or_equal_to: 1)
    |> unique_constraint(:sentence_id,
      name: :user_listening_history_user_id_sentence_id_index
    )
  end
end
