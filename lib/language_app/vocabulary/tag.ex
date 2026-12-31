defmodule LanguageApp.Vocabulary.Tag do
  @moduledoc """
  A user-defined vocabulary tag (for example "Lesson 1", "Class 5", "Teacher
  Mary", or "Food words").

  Tags are owned by a single user, and a word-progress row may have zero or
  more tags. Names are unique per user after trimming.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Vocabulary.WordTag

  @type t :: %__MODULE__{}

  schema "vocab_tags" do
    belongs_to :user, User

    has_many :word_tags, WordTag, foreign_key: :tag_id, on_delete: :delete_all

    field :name, :string

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Changeset for creating or renaming a tag.

  `user_id` is set programmatically by the context and is intentionally not
  castable.
  """
  def changeset(tag, attrs) do
    tag
    |> cast(attrs, [:name])
    |> update_change(:name, &clean_name/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 40)
    |> unique_constraint(:name, name: :vocab_tags_user_id_name_index)
  end

  defp clean_name(name) when is_binary(name), do: String.trim(name)
  defp clean_name(name), do: name
end
