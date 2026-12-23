defmodule LanguageApp.Library.UserListeningMiss do
  @moduledoc """
  A sentence the learner answered below the passing score in the listening
  game and still needs to get right.

  There is at most one row per `(user_id, sentence_id)`. Passing the sentence
  in a later game deletes the row; failing it again increments `miss_count`
  and updates `last_score`/`last_missed_at`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.Sentence

  @type t :: %__MODULE__{}

  schema "user_listening_misses" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :sentence, Sentence

    field :miss_count, :integer, default: 1
    field :last_score, :integer
    field :last_missed_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for mutable miss metadata. `user_id` and `sentence_id` are set
  programmatically by `LanguageApp.Library.ListeningMisses`.
  """
  def changeset(miss, attrs) do
    miss
    |> cast(attrs, [:miss_count, :last_score, :last_missed_at])
    |> validate_required([:miss_count])
    |> validate_number(:miss_count, greater_than_or_equal_to: 1)
    |> validate_number(:last_score,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100
    )
    |> unique_constraint(:sentence_id,
      name: :user_listening_misses_user_id_sentence_id_index
    )
  end
end
