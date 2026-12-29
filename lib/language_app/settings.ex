defmodule LanguageApp.Settings do
  @moduledoc """
  User settings context: get and update per-user display/reader preferences.

  `get_user_settings/1` never writes to the database: if the user has no row
  yet it returns an unsaved `%UserSettings{}` populated with defaults and the
  user id. `update_user_settings/2` inserts or updates the row.

  ## Examples

      settings = Settings.get_user_settings(user.id)
      settings.theme #=> "light"
      {:ok, settings} = Settings.update_user_settings(user.id, %{theme: "warm", font_size: "large"})
  """

  alias LanguageApp.Accounts.User
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings

  @doc """
  Returns a map of default preference values:

  `%{pinyin_mode: "smart", show_english: false, tone_colors: true,
  theme: "light", font_size: "medium", playback_speed: 1.0, auto_scroll: true,
  continuous_reading: true, flashcard_mode: "read", shadow_reading: false,
  shadow_pause_seconds: 3.0, repeat_sentence: false, repeat_pause_seconds: 3.0}`.
  """
  @spec defaults() :: map()
  def defaults, do: UserSettings.defaults()

  @doc """
  Gets the user's settings, returning defaults (as an unsaved struct with
  `user_id` set) when no row exists yet.
  """
  @spec get_user_settings(integer()) :: UserSettings.t()
  def get_user_settings(user_id) when is_integer(user_id) do
    Repo.get_by(UserSettings, user_id: user_id) || UserSettings.default_for(user_id)
  end

  @doc """
  Gets the persisted `%UserSettings{}` row for the user, or `nil` when the user
  has never saved settings. Useful when distinguishing an explicit choice from
  defaults.
  """
  @spec get_persisted_user_settings(integer()) :: UserSettings.t() | nil
  def get_persisted_user_settings(user_id) when is_integer(user_id) do
    Repo.get_by(UserSettings, user_id: user_id)
  end

  @doc """
  Returns a changeset for settings (for forms). Accepts a `%UserSettings{}`
  struct or a user id.
  """
  @spec change_user_settings(UserSettings.t() | integer(), map()) :: Ecto.Changeset.t()
  def change_user_settings(settings_or_user_id, attrs \\ %{})

  def change_user_settings(%UserSettings{} = settings, attrs) do
    UserSettings.changeset(settings, attrs)
  end

  def change_user_settings(user_id, attrs) when is_integer(user_id) do
    UserSettings.changeset(get_user_settings(user_id), attrs)
  end

  @doc """
  Updates (or creates) the user's settings.

  Accepts any subset of the preference fields: `pinyin_mode`, `show_english`,
  `tone_colors`, `theme`, `font_size`, `playback_speed`, `auto_scroll`,
  `continuous_reading`, `flashcard_mode`, `shadow_reading`, `shadow_pause_seconds`,
  `repeat_sentence`, `repeat_pause_seconds`.

  Returns `{:ok, %UserSettings{}}` or `{:error, changeset}`.
  """
  @spec update_user_settings(integer(), map()) ::
          {:ok, UserSettings.t()} | {:error, Ecto.Changeset.t()}
  def update_user_settings(user_id, attrs) when is_integer(user_id) and is_map(attrs) do
    settings = Repo.get_by(UserSettings, user_id: user_id) || %UserSettings{user_id: user_id}

    settings
    |> UserSettings.changeset(attrs)
    |> ensure_user_exists(user_id)
    |> Repo.insert_or_update()
  end

  @doc """
  Ensures a persisted settings row exists for the user, inserting defaults if
  missing. Returns `{:ok, settings}` or `{:error, changeset}`.
  """
  @spec ensure_user_settings(integer()) ::
          {:ok, UserSettings.t()} | {:error, Ecto.Changeset.t()}
  def ensure_user_settings(user_id) when is_integer(user_id) do
    case Repo.get_by(UserSettings, user_id: user_id) do
      %UserSettings{} = settings ->
        {:ok, settings}

      nil ->
        %UserSettings{user_id: user_id}
        |> UserSettings.changeset(%{})
        |> ensure_user_exists(user_id)
        |> Repo.insert()
    end
  end

  # SQLite does not report the violated FK constraint name, so check the user
  # explicitly to return a changeset error instead of raising.
  defp ensure_user_exists(%Ecto.Changeset{valid?: false} = changeset, _user_id), do: changeset

  defp ensure_user_exists(changeset, user_id) do
    if is_nil(Repo.get(User, user_id)) do
      Ecto.Changeset.add_error(changeset, :user_id, "does not exist")
    else
      changeset
    end
  end
end
