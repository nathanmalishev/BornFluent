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
    * `"known_words"` - generate from the words the learner has marked known

  `vocab_preference` controls which of the user's saved words are offered to
  the generator as preferred vocabulary:

    * `"level"` - only the dictionary vocabulary for the chosen HSK level
    * `"my_words"` - prefer words from the user's own word list (known,
      learning, and needs-practice words)

  `word_list` is stored as JSON text via `LanguageApp.Ecto.JSON` and exposed as
  a list of simplified Chinese words. There is no maximum word count and words
  may be at any HSK level; the generator treats the list as a vocabulary pool
  and uses as many words as fit the chosen story HSK level.

  `max_story_tokens` sets the maximum story length in Chinese word tokens
  (minimum 30, maximum 500, default 200). The validator enforces both the
  global minimum and this selected maximum.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias LanguageApp.Accounts.User
  alias LanguageApp.Content.StoryLength
  alias LanguageApp.CustomStories.WordPool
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

    field :title, :string
    field :kind, :string, default: "word_list"
    field :format, :string, default: "story"
    field :prompt, :string
    field :hsk_level, :integer
    field :max_story_tokens, :integer, default: 200
    field :vocab_preference, :string, default: "level"
    field :voice, :string
    field :word_list, JSON, default: []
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
  `:max_story_tokens`, `:vocab_preference`, `:voice`, and `:word_list`.
  `user_id`, `story_id`, `status`, and `error` are managed by
  `LanguageApp.CustomStories`.
  """
  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :kind,
      :format,
      :prompt,
      :title,
      :hsk_level,
      :max_story_tokens,
      :vocab_preference,
      :voice,
      :word_list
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
    |> validate_length(:title, max: 200)
    |> validate_length(:prompt, max: @max_prompt_length)
    |> validate_inclusion(:vocab_preference, @vocab_preferences)
    |> validate_number(:hsk_level,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 9,
      message: "must be between 1 and 9"
    )
    |> validate_number(:max_story_tokens,
      greater_than_or_equal_to: StoryLength.min_tokens(),
      less_than_or_equal_to: StoryLength.max_tokens(),
      message:
        "must be between #{StoryLength.min_tokens()} and #{StoryLength.max_tokens()} tokens"
    )
    |> validate_voice()
    |> validate_kind_fields()
  end

  @doc "Internal changeset for lifecycle/status fields managed by the server."
  def internal_changeset(request, attrs) do
    request
    |> cast(attrs, [:status, :story_id, :error])
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
  end

  defp validate_voice(changeset) do
    case get_field(changeset, :voice) do
      nil ->
        changeset

      voice when is_binary(voice) ->
        trimmed = String.trim(voice)

        if trimmed != "" and LanguageApp.Content.Speech.valid_voice?(trimmed) do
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
    case get_field(changeset, :word_list) do
      words when is_list(words) ->
        if words == [] do
          add_error(changeset, :word_list, "add at least one Chinese word")
        else
          validate_words(changeset, words)
        end

      _ ->
        add_error(changeset, :word_list, "must be a list of Chinese words")
    end
  end

  defp validate_words(changeset, words) do
    levels_by_word = WordPool.levels_by_word(words)

    Enum.reduce(words, changeset, fn word, acc ->
      cond do
        not is_binary(word) or not Regex.match?(~r/^\p{Han}+$/u, word) ->
          add_error(acc, :word_list, "\"#{inspect(word)}\" must be a Chinese word")

        is_integer(Map.get(levels_by_word, word)) ->
          acc

        true ->
          case LanguageApp.Vocabulary.get_dictionary_entry_by_simplified(word) do
            %{hsk_level: nil} ->
              add_error(acc, :word_list, "\"#{word}\" does not have an HSK level")

            _ ->
              add_error(
                acc,
                :word_list,
                "\"#{word}\" is not in the HSK dictionary or made only of HSK words"
              )
          end
      end
    end)
  end
end
