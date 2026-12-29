defmodule LanguageApp.Vocabulary.CategoryTombstone do
  @moduledoc """
  Tracks web-side category renames/deletions so stale mobile snapshots cannot
  recreate an old category or restore its word assignments.

  `replacement_category_id` points at the renamed category for renames and is
  nil for deletions; the database clears it automatically if that category is
  later deleted.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Vocabulary.Category

  @type t :: %__MODULE__{}

  schema "vocab_category_tombstones" do
    belongs_to :user, LanguageApp.Accounts.User
    belongs_to :replacement_category, Category

    field :name, :string
    field :changed_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(tombstone, attrs) do
    tombstone
    |> cast(attrs, [:name, :replacement_category_id, :changed_at])
    |> validate_required([:name, :changed_at])
    |> validate_length(:name, min: 1, max: 40)
    |> unique_constraint([:user_id, :name])
  end
end
