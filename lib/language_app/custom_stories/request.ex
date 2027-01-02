defmodule LanguageApp.CustomStories.Request do
  @moduledoc """
  A user's custom-story generation request.

  Stores the story kind (`kind`), story format (`format`: `"story"` or
  `"dialogue"`), optional story prompt (`prompt`), submitted word list,
  optional story title (`title`), and generation settings
  (`hsk_level`, `max_story_tokens`, `vocab_preference`, `voice`) plus queue lifecycle state
  (`queued`/`processing`/`published`/`failed`) and the latest generated
  `story_id`.

  Kinds:

    * `"prompt"` - generate from a learner-written story prompt/premise
    * `"word_list"` - generate from a submitted custom word/phrase pool
    * `"known_words"` - generate from any words in the learner's word list

  `vocab_preference` controls which of the user's saved words are offered to
  the generator as preferred vocabulary:

    * `"level"` - only the dictionary vocabulary for the chosen HSK level
    * `"my_words"` - prefer words from the user's own word list (known,
      learning, and needs-practice words)

  `word_list` is stored as JSON text via `LanguageApp.Ecto.JSON` and exposed as
  a list of simplified Chinese words. There is no maximum word count and words
  may be at any HSK level; the generator treats the list as the story's primary
  vocabulary mandate, builds the plot around as many selected words as possible,
  and never fails solely because a word is above the chosen level or hard.
  Words that are not in the HSK dictionary (or fully tokenizable into HSK
  words) are discarded by `LanguageApp.CustomStories` instead of blocking
  submission.

  `tag_ids` stores optional user-owned vocabulary tag/category ids (via
  `LanguageApp.Ecto.JSON`). For `kind: "known_words"` it restricts the word pool
  to words in those categories; for `kind: "word_list"` those category words are
  merged into the selected word pool.

  `max_story_tokens` sets the maximum story length in Chinese word tokens
  (minimum 30, maximum 500, default 90). The validator enforces both the
  global minimum and this selected maximum. Credits are charged at 1 credit
  per Chinese word token; `credits_charged` tracks the credit balance
  currently held or settled for the request.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Content.StoryLength
  alias LanguageApp.Ecto.JSON
  alias LanguageApp.Library.Story

  @vocab_preferences ~w(level my_words)
  @kinds ~w(prompt word_list known_words)
  @formats ~w(story dialogue)
  @statuses ~w(queued processing published failed)
  @max_prompt_length 2000

  @type vocab_preference :: String.t()
  @type status :: String.t()
  @type t :: %__MODULE__{}

  schema "custom_story_requests" do
    belongs_to :user, User
    belongs_to :story, Story

    field :language_code, :string, default: "zh"
    field :title, :string
    field :kind, :string, default: "word_list"
    field :format, :string, default: "story"
    field :prompt, :string
    field :hsk_level, :integer
    field :max_story_tokens, :integer, default: 90
    field :credits_charged, :integer, default: 0
    field :vocab_preference, :string, default: "level"
    field :voice, :string
    field :word_list, JSON, default: []
    field :tag_ids, JSON, default: []
    field :status, :string, default: "queued"
    field :error, :string

    timestamps(type: :utc_datetime)
  end

  @doc "Allowed vocabulary preference values."
  def vocab_preferences, do: @vocab_preferences

  @doc "Allowed custom story kinds."
  def kinds, do: @kinds

  @doc "Allowed story formats (`story` or `dialogue`)."
  def formats, do: @formats

  @doc "Allowed request lifecycle statuses."
  def statuses, do: @statuses

  @doc """
  User-facing changeset for submitting a custom-story request.

  Casts `:kind`, `:format`, `:prompt`, `:title`, `:hsk_level`,
  `:max_story_tokens`, `:vocab_preference`, `:voice`, `:word_list`, and
  `:tag_ids`.
  `user_id`, `story_id`, `status`, and `error` are managed by
  `LanguageApp.CustomStories`.
  """
  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :language_code,
      :kind,
      :format,
      :prompt,
      :title,
      :hsk_level,
      :max_story_tokens,
      :vocab_preference,
      :voice,
      :word_list,
      :tag_ids
    ])
    |> validate_required([
      :kind,
      :format,
      :hsk_level,
      :max_story_tokens,
      :vocab_preference,
      :voice
    ])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:format, @formats)
    |> validate_inclusion(:language_code, ~w(zh ru es fr))
    |> validate_length(:title, max: 200)
    |> validate_length(:prompt, max: @max_prompt_length)
    |> validate_inclusion(:vocab_preference, @vocab_preferences)
    |> validate_level_range()
    |> validate_number(:max_story_tokens,
      greater_than_or_equal_to: StoryLength.min_tokens(),
      less_than_or_equal_to: StoryLength.max_tokens(),
      message:
        "must be between #{StoryLength.min_tokens()} and #{StoryLength.max_tokens()} tokens"
    )
    |> validate_voice()
    |> validate_tag_ids()
    |> validate_kind_fields()
  end

  @doc "Internal changeset for lifecycle/status fields managed by the server."
  def internal_changeset(request, attrs) do
    request
    |> cast(attrs, [:status, :story_id, :error, :credits_charged])
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
  end

  defp validate_tag_ids(changeset) do
    case get_field(changeset, :tag_ids) do
      ids when is_list(ids) ->
        if Enum.all?(ids, &is_integer/1) do
          changeset
        else
          add_error(changeset, :tag_ids, "must be a list of category ids")
        end

      _ ->
        add_error(changeset, :tag_ids, "must be a list of category ids")
    end
  end

  defp validate_level_range(changeset) do
    language = get_field(changeset, :language_code) || "zh"
    lang_module = LanguageApp.Languages.get(language) || LanguageApp.Languages.default()
    min_level = lang_module.level_range().first
    max_level = lang_module.level_range().last
    level = get_field(changeset, :hsk_level)

    if is_nil(level) or (is_integer(level) and level >= min_level and level <= max_level) do
      changeset
    else
      add_error(changeset, :hsk_level, "must be between #{min_level} and #{max_level}")
    end
  end

  defp validate_voice(changeset) do
    case get_field(changeset, :voice) do
      nil ->
        changeset

      voice when is_binary(voice) ->
        trimmed = String.trim(voice)

        language = get_field(changeset, :language_code)

        if trimmed != "" and LanguageApp.Content.Speech.valid_voice?(trimmed, language) do
          changeset
        else
          add_error(changeset, :voice, "is not an available voice")
        end

      _ ->
        add_error(changeset, :voice, "is not an available voice")
    end
  end

  defp validate_kind_fields(changeset) do
    case get_field(changeset, :kind) do
      "prompt" ->
        changeset
        |> validate_prompt()

      "known_words" ->
        changeset

      "word_list" ->
        validate_word_list(changeset)

      _ ->
        changeset
    end
  end

  defp validate_prompt(changeset) do
    case get_field(changeset, :prompt) do
      prompt when is_binary(prompt) ->
        if String.trim(prompt) == "" do
          add_error(changeset, :prompt, "describe the story you want")
        else
          changeset
        end

      _ ->
        add_error(changeset, :prompt, "describe the story you want")
    end
  end

  defp validate_word_list(changeset) do
    tag_ids = get_field(changeset, :tag_ids) || []

    case get_field(changeset, :word_list) do
      [] ->
        if tag_ids == [] do
          add_error(changeset, :word_list, "add at least one Chinese word")
        else
          changeset
        end

      words when is_list(words) ->
        changeset

      _ ->
        add_error(changeset, :word_list, "must be a list of Chinese words")
    end
  end
end
