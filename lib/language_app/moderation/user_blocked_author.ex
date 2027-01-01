defmodule LanguageApp.Moderation.UserBlockedAuthor do
  @moduledoc """
  A per-viewer block on an author username.

  Usernames are stored trimmed and lowercased to match
  `LanguageApp.Accounts.User`; blocking is idempotent and works even if the
  username has not signed up yet.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User

  @max_username_length 30

  @type t :: %__MODULE__{}

  schema "user_blocked_authors" do
    belongs_to :blocker, User
    field :blocked_username, :string

    timestamps(type: :utc_datetime)
  end

  @doc "Maximum username length accepted by block/unblock."
  def max_username_length, do: @max_username_length

  @doc """
  Changeset for a blocked author row. Normalizes `blocked_username` to
  trimmed lowercase and requires a non-empty value of at most 30 characters.
  """
  def changeset(blocked_author, attrs) do
    blocked_author
    |> cast(attrs, [:blocked_username])
    |> normalize_username()
    |> validate_username()
    |> unique_constraint(:blocked_username,
      name: :user_blocked_authors_blocker_id_blocked_username_index
    )
  end

  defp normalize_username(changeset) do
    case get_change(changeset, :blocked_username) do
      value when is_binary(value) ->
        normalized = value |> String.trim() |> String.downcase()

        if normalized == value do
          changeset
        else
          put_change(changeset, :blocked_username, normalized)
        end

      _ ->
        changeset
    end
  end

  defp validate_username(changeset) do
    case get_field(changeset, :blocked_username) do
      username when is_binary(username) ->
        if String.length(username) > 0 and String.length(username) <= @max_username_length do
          changeset
        else
          add_error(changeset, :blocked_username, "is invalid")
        end

      _ ->
        add_error(changeset, :blocked_username, "is invalid")
    end
  end
end
