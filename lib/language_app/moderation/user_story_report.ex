defmodule LanguageApp.Moderation.UserStoryReport do
  @moduledoc """
  A learner-submitted report about a published community story.

  `reporter_id` and `story_id` are set programmatically by
  `LanguageApp.Moderation`; only `reason` and optional `details` are cast from
  request input. Reports start in the `"open"` moderation status.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Library.Story

  @reasons ~w(spam offensive inaccurate harmful other)
  @max_details_length 1000

  @type t :: %__MODULE__{}

  schema "user_story_reports" do
    belongs_to :reporter, User
    belongs_to :story, Story

    field :reason, :string
    field :details, :string
    field :status, :string, default: "open"
    field :reviewed_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc "Allowed report reasons."
  def reasons, do: @reasons

  @doc "Maximum optional details length."
  def max_details_length, do: @max_details_length

  @doc """
  Changeset for a story report. Validates `reason` is one of `reasons/0`
  and trims `details` (collapsing blank to nil), enforcing the 1000-character
  limit.
  """
  def changeset(report, attrs) do
    report
    |> cast(attrs, [:reason, :details])
    |> trim_string(:reason)
    |> trim_string(:details)
    |> validate_reason()
    |> validate_length(:details, max: @max_details_length)
  end

  defp validate_reason(changeset) do
    if get_field(changeset, :reason) in @reasons or Keyword.has_key?(changeset.errors, :reason) do
      changeset
    else
      add_error(changeset, :reason, "is invalid")
    end
  end

  defp trim_string(changeset, field) do
    case get_change(changeset, field) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> put_change(changeset, field, nil)
          trimmed -> put_change(changeset, field, trimmed)
        end

      _ ->
        changeset
    end
  end
end
