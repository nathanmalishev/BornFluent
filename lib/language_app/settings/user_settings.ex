defmodule LanguageApp.Settings.UserSettings do
  @moduledoc """
  Per-user reader/display preferences.

  Defaults:

    * `pinyin_mode`: `"smart"` (allowed: `"off"`, `"smart"`, `"full"`)
    * `show_english`: `false`
    * `tone_colors`: `true`
    * `theme`: `"light"` (allowed: `"dark"`, `"light"`, `"warm"`)
    * `font_size`: `"medium"` (allowed: `"small"`, `"medium"`, `"large"`, `"xlarge"`)
    * `playback_speed`: `1.0` (float, 0.25 < speed <= 3.0)
    * `auto_scroll`: `true` (follows the highlighted word during playback)
    * `continuous_reading`: `true` (shows the whole story on one page instead of
      a chapter at a time)
    * `flashcard_mode`: `"read"` (allowed: `"read"`, `"listen"`, `"both"`)
    * `shadow_reading`: `false` (pauses after each sentence for practice)
    * `shadow_pause_seconds`: `3.0` (float, 1.0 <= seconds <= 30.0)
    * `repeat_sentence`: `false` (replays each sentence once while playing)
    * `repeat_pause_seconds`: `3.0` (float, 1.0 <= seconds <= 30.0; pause before replaying)

  There is one row per user (`user_id` is unique).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @pinyin_modes ~w(off smart full)
  @themes ~w(dark light warm)
  @font_sizes ~w(small medium large xlarge)
  @flashcard_modes ~w(read listen both)
  @defaults %{
    default_language: "zh",
    pinyin_mode: "smart",
    show_english: false,
    tone_colors: true,
    theme: "light",
    font_size: "medium",
    playback_speed: 1.0,
    auto_scroll: true,
    continuous_reading: true,
    flashcard_mode: "read",
    shadow_reading: false,
    shadow_pause_seconds: 3.0,
    repeat_sentence: false,
    repeat_pause_seconds: 3.0
  }

  @type t :: %__MODULE__{}

  schema "user_settings" do
    belongs_to :user, LanguageApp.Accounts.User

    field :default_language, :string, default: "zh"
    field :pinyin_mode, :string, default: "smart"
    field :show_english, :boolean, default: false
    field :tone_colors, :boolean, default: true
    field :theme, :string, default: "light"
    field :font_size, :string, default: "medium"
    field :playback_speed, :float, default: 1.0
    field :auto_scroll, :boolean, default: true
    field :continuous_reading, :boolean, default: true
    field :flashcard_mode, :string, default: "read"
    field :shadow_reading, :boolean, default: false
    field :shadow_pause_seconds, :float, default: 3.0
    field :repeat_sentence, :boolean, default: false
    field :repeat_pause_seconds, :float, default: 3.0

    timestamps(type: :utc_datetime)
  end

  @doc "Allowed pinyin display modes."
  def pinyin_modes, do: @pinyin_modes

  @doc "Allowed theme names."
  def themes, do: @themes

  @doc "Allowed font sizes."
  def font_sizes, do: @font_sizes

  @doc "Allowed flashcard study modes."
  def flashcard_modes, do: @flashcard_modes

  @doc "Map of default preference values."
  def defaults, do: @defaults

  @doc "Builds an unsaved settings struct with defaults for the given user id."
  def default_for(user_id \\ nil), do: %__MODULE__{user_id: user_id}

  @doc """
  Changeset for user settings. `user_id` is set programmatically and is not
  castable.
  """
  def changeset(settings, attrs) do
    settings
    |> cast(attrs, [
      :default_language,
      :pinyin_mode,
      :show_english,
      :tone_colors,
      :theme,
      :font_size,
      :playback_speed,
      :auto_scroll,
      :continuous_reading,
      :flashcard_mode,
      :shadow_reading,
      :shadow_pause_seconds,
      :repeat_sentence,
      :repeat_pause_seconds
    ])
    |> validate_required([
      :default_language,
      :pinyin_mode,
      :show_english,
      :tone_colors,
      :theme,
      :font_size,
      :playback_speed,
      :auto_scroll,
      :continuous_reading,
      :flashcard_mode,
      :shadow_reading,
      :shadow_pause_seconds,
      :repeat_sentence,
      :repeat_pause_seconds
    ])
    |> validate_inclusion(:default_language, ~w(zh ru es fr))
    |> validate_inclusion(:pinyin_mode, @pinyin_modes)
    |> validate_inclusion(:theme, @themes)
    |> validate_inclusion(:font_size, @font_sizes)
    |> validate_inclusion(:flashcard_mode, @flashcard_modes)
    |> validate_number(:playback_speed, greater_than: 0.25, less_than_or_equal_to: 3.0)
    |> validate_number(:shadow_pause_seconds,
      greater_than_or_equal_to: 1.0,
      less_than_or_equal_to: 30.0
    )
    |> validate_number(:repeat_pause_seconds,
      greater_than_or_equal_to: 1.0,
      less_than_or_equal_to: 30.0
    )
    |> unique_constraint(:user_id)
  end
end
