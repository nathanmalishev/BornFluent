defmodule LanguageApp.Library.UserListeningMissTombstone do
  @moduledoc """
  Durable listening clear tombstone per `(user_id, sentence_id)`.

  Passing a sentence (or an authorized sync deletion/clear) records when the
  miss was cleared so a stale offline snapshot cannot restore an older miss.
  A newer failed grade removes the tombstone.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Library.Sentence

  @type t :: %__MODULE__{}

  schema "user_listening_miss_tombstones" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :sentence, Sentence

    field :cleared_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc "Changeset for tombstone metadata."
  def changeset(tombstone, attrs) do
    tombstone
    |> cast(attrs, [:cleared_at])
    |> validate_required([:cleared_at])
    |> unique_constraint(:sentence_id,
      name: :user_listening_miss_tombstones_user_id_sentence_id_index
    )
  end
end
