defmodule LanguageApp.MobileAPI.ListeningClearWatermark do
  @moduledoc """
  Per-user, per-language clear watermark for destructive listening-miss sync
  snapshots. Keeps an empty Russian snapshot from clearing Chinese misses.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "user_listening_clear_watermarks" do
    belongs_to :user, LanguageApp.Accounts.User

    field :language_code, :string, default: "zh"
    field :cleared_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(watermark, attrs) do
    watermark
    |> cast(attrs, [:user_id, :language_code, :cleared_at])
    |> validate_required([:user_id, :language_code, :cleared_at])
    |> unique_constraint([:user_id, :language_code])
  end
end
