defmodule LanguageApp.Vocabulary.TagTombstone do
  @moduledoc """
  Tracks web-side tag renames/deletions so stale mobile snapshots cannot
  recreate an old tag or restore its word assignments.

  `replacement_tag_id` points at the renamed tag for renames and is nil for
  deletions; the database clears it automatically if that tag is later deleted.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Vocabulary.Tag

  @type t :: %__MODULE__{}

  schema "vocab_tag_tombstones" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :replacement_tag, Tag

    field :name, :string
    field :changed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(tombstone, attrs) do
    tombstone
    |> cast(attrs, [:name, :replacement_tag_id, :changed_at])
    |> validate_required([:name, :changed_at])
    |> validate_length(:name, min: 1, max: 40)
  end
end
