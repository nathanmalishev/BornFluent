defmodule LanguageApp.Vocabulary.Category do
  @moduledoc """
  A user-defined vocabulary category (for example "Lesson 1" or "Food words").

  Categories are owned by a single user and word progress rows may optionally
  point at one category. Names are unique per user after trimming.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Vocabulary.UserWordProgress

  @type t :: %__MODULE__{}

  schema "vocab_categories" do
    belongs_to :user, User

    has_many :word_progress, UserWordProgress,
      foreign_key: :category_id,
      on_delete: :nilify_all

    field :name, :string

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Changeset for creating or renaming a category.

  `user_id` is set programmatically by the context and is intentionally not
  castable.
  """
  def changeset(category, attrs) do
    category
    |> cast(attrs, [:name])
    |> update_change(:name, &clean_name/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 40)
    |> unique_constraint(:name, name: :vocab_categories_user_id_name_index)
  end

  defp clean_name(name) when is_binary(name), do: String.trim(name)
  defp clean_name(name), do: name
end
