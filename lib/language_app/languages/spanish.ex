defmodule LanguageApp.Languages.Spanish do
  @moduledoc """
  Spanish language configuration.

  Levels are CEFR bands mapped to integers 1..6 (1 = A1 ... 6 = C2). Spanish
  content has its own dictionary, tokenizer, prompts, validator, voices, and
  seed manifest. Reading aid shows stress-marked Spanish orthography. Listening
  and number games are enabled; tone-only and Mandarin pronunciation assessment
  features are disabled.
  """

  @behaviour LanguageApp.Languages

  alias LanguageApp.Content.Speech
  alias LanguageApp.Content.Prompts.Spanish, as: SpanishPrompts
  alias LanguageApp.Content.Validator.Spanish, as: SpanishValidator
  alias LanguageApp.Content.Tokenizer.Spanish, as: SpanishTokenizer

  @labels %{1 => "A1", 2 => "A2", 3 => "B1", 4 => "B2", 5 => "C1", 6 => "C2"}
  @label_to_level Map.new(@labels, fn {level, label} -> {label, level} end)

  @impl true
  def code, do: "es"

  @impl true
  def name, do: "Spanish"

  @impl true
  def locale, do: "es-ES"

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

      true ->
        Map.get(@label_to_level, trimmed)
    end
  end

  def level_from_string(value) when is_integer(value) and value in 1..6, do: value
  def level_from_string(_), do: nil

  @impl true
  def features do
    %{
      code: "es",
      label: "Spanish",
      locale: "es-ES",
      reading_aid: true,
      reading_aid_label: "Stress marks",
      reading_aid_modes: ~w(off smart full),
      tones: false,
      tone_colors: false,
      tone_guesser: false,
      number_games: true,
      listening_game: true,
      custom_stories: true,
      car_mode: true,
      assessment: false
    }
  end

  @impl true
  def speech do
    %{
      locale: "es-ES",
      default_word_voice: "es-ES-ElviraNeural",
      female_voices: ["es-ES-ElviraNeural", "es-ES-XimenaNeural"],
      male_voices: ["es-ES-AlvaroNeural"],
      voices: [
        "es-ES-ElviraNeural",
        "es-ES-XimenaNeural",
        "es-ES-AlvaroNeural"
      ],
      english_voice: Speech.default_english_voice()
    }
  end

  @impl true
  def prompt_pack, do: SpanishPrompts

  @impl true
  def validator, do: SpanishValidator

  @impl true
  def tokenizer, do: SpanishTokenizer

  @impl true
  def data do
    %{
      code: "es",
      dictionary_path: "priv/data/es/words.json",
      dictionary_priv_relative: "data/es/words.json",
      manifest_path: "priv/repo/seed_data/es/stories.json",
      manifest_priv_relative: "repo/seed_data/es/stories.json",
      storage_prefix: "es/seed",
      slug_prefix: "es",
      level_system: "cefr"
    }
  end
end
