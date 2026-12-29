defmodule LanguageApp.Languages.Russian do
  @moduledoc """
  Russian language configuration.

  Levels are CEFR bands mapped to integers 1..6 (1 = A1 ... 6 = C2). Russian
  content has its own dictionary, morphology-aware tokenizer, prompts,
  validator, voices, and seed manifest. Chinese-only features (tones, tone
  guesser, number games, Mandarin pronunciation assessment) are disabled.
  """

  @behaviour LanguageApp.Languages

  alias LanguageApp.Content.Speech
  alias LanguageApp.Content.Prompts.Russian, as: RussianPrompts
  alias LanguageApp.Content.Validator.Russian, as: RussianValidator
  alias LanguageApp.Content.Tokenizer.Russian, as: RussianTokenizer

  @labels %{1 => "A1", 2 => "A2", 3 => "B1", 4 => "B2", 5 => "C1", 6 => "C2"}

  @impl true
  def code, do: "ru"

  @impl true
  def name, do: "Russian"

  @impl true
  def locale, do: "ru-RU"

  @impl true
  def level_range, do: 1..6

  @impl true
  def level_label(level), do: Map.get(@labels, level, "A#{level}")

  @impl true
  def level_from_string(value) when is_binary(value) do
    trimmed = value |> String.trim() |> String.upcase()

    cond do
      Regex.match?(~r/^\d+$/, trimmed) ->
        case Integer.parse(trimmed) do
          {level, ""} when level in 1..6 -> level
          _ -> nil
        end

      Map.has_key?(Map.new(@labels, fn {k, v} -> {v, k} end), trimmed) ->
        Map.new(@labels, fn {k, v} -> {v, k} end) |> Map.get(trimmed)

      true ->
        nil
    end
  end

  def level_from_string(value) when is_integer(value) and value in 1..6, do: value
  def level_from_string(_), do: nil

  @impl true
  def features do
    %{
      code: "ru",
      label: "Russian",
      locale: "ru-RU",
      reading_aid: true,
      reading_aid_label: "Stress marks",
      reading_aid_modes: ~w(off smart full),
      tones: false,
      tone_colors: false,
      tone_guesser: false,
      number_games: false,
      listening_game: false,
      custom_stories: true,
      car_mode: true,
      assessment: false
    }
  end

  @impl true
  def speech do
    %{
      locale: "ru-RU",
      default_word_voice: "ru-RU-SvetlanaNeural",
      female_voices: ["ru-RU-SvetlanaNeural", "ru-RU-DariyaNeural"],
      male_voices: ["ru-RU-DmitryNeural"],
      voices: [
        "ru-RU-SvetlanaNeural",
        "ru-RU-DariyaNeural",
        "ru-RU-DmitryNeural"
      ],
      english_voice: Speech.default_english_voice()
    }
  end

  @impl true
  def prompt_pack, do: RussianPrompts

  @impl true
  def validator, do: RussianValidator

  @impl true
  def tokenizer, do: RussianTokenizer

  @impl true
  def data do
    %{
      code: "ru",
      dictionary_path: "priv/data/ru/words.json",
      dictionary_priv_relative: "data/ru/words.json",
      manifest_path: "priv/repo/seed_data/ru/stories.json",
      manifest_priv_relative: "repo/seed_data/ru/stories.json",
      storage_prefix: "ru/seed",
      slug_prefix: "ru",
      level_system: "cefr"
    }
  end
end
