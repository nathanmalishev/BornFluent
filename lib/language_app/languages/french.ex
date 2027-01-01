defmodule LanguageApp.Languages.French do
  @moduledoc """
  French language configuration.

  Levels are CEFR bands mapped to integers 1..6 (1 = A1 ... 6 = C2). French
  content has its own dictionary, tokenizer, prompts, validator, voices, and
  seed manifest. French orthography already carries its accents, so no
  separate reading aid is shown. Listening and number games are enabled;
  tone-only and Mandarin pronunciation assessment features are disabled.
  """

  @behaviour LanguageApp.Languages

  alias LanguageApp.Content.Speech
  alias LanguageApp.Content.Prompts.French, as: FrenchPrompts
  alias LanguageApp.Content.Validator.French, as: FrenchValidator
  alias LanguageApp.Content.Tokenizer.French, as: FrenchTokenizer

  @labels %{1 => "A1", 2 => "A2", 3 => "B1", 4 => "B2", 5 => "C1", 6 => "C2"}
  @label_to_level Map.new(@labels, fn {level, label} -> {label, level} end)

  @impl true
  def code, do: "fr"

  @impl true
  def name, do: "French"

  @impl true
  def locale, do: "fr-FR"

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
      code: "fr",
      label: "French",
      locale: "fr-FR",
      reading_aid: false,
      reading_aid_label: nil,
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
      locale: "fr-FR",
      default_word_voice: "fr-FR-DeniseNeural",
      female_voices: ["fr-FR-DeniseNeural", "fr-FR-EloiseNeural"],
      male_voices: ["fr-FR-HenriNeural"],
      voices: [
        "fr-FR-DeniseNeural",
        "fr-FR-EloiseNeural",
        "fr-FR-HenriNeural"
      ],
      english_voice: Speech.default_english_voice()
    }
  end

  @impl true
  def prompt_pack, do: FrenchPrompts

  @impl true
  def validator, do: FrenchValidator

  @impl true
  def tokenizer, do: FrenchTokenizer

  @impl true
  def data do
    %{
      code: "fr",
      dictionary_path: "priv/data/fr/words.json",
      dictionary_priv_relative: "data/fr/words.json",
      manifest_path: "priv/repo/seed_data/fr/stories.json",
      manifest_priv_relative: "repo/seed_data/fr/stories.json",
      storage_prefix: "fr/seed",
      slug_prefix: "fr",
      level_system: "cefr"
    }
  end
end
