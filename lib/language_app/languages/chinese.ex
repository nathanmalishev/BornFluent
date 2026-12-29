defmodule LanguageApp.Languages.Chinese do
  @moduledoc """
  Mandarin Chinese language configuration.

  Delegates all behavior to the existing Mandarin-specific modules so existing
  content, data, prompts, validators, tokenizer, voices and tests remain
  byte-for-byte compatible.
  """

  @behaviour LanguageApp.Languages

  alias LanguageApp.Content.{Prompts, Speech, Tokenizer, Validator}

  @impl true
  def code, do: "zh"

  @impl true
  def name, do: "Chinese"

  @impl true
  def locale, do: "zh-CN"

  @impl true
  def level_range, do: 1..9

  @impl true
  def level_label(level) when level in 1..9, do: "HSK #{level}"
  def level_label(level), do: "HSK #{level}"

  @impl true
  def level_from_string(value) when is_binary(value) do
    trimmed = String.trim(value)
    upper = String.upcase(trimmed)

    cond do
      Regex.match?(~r/^\d+$/, trimmed) ->
        case Integer.parse(trimmed) do
          {level, ""} when level in 1..9 -> level
          _ -> nil
        end

      match = Regex.run(~r/^HSK\s*(\d+)$/i, upper) ->
        case match do
          [_, digits] ->
            case Integer.parse(digits) do
              {level, ""} when level in 1..9 -> level
              _ -> nil
            end

          _ ->
            nil
        end

      true ->
        nil
    end
  end

  def level_from_string(value) when is_integer(value) and value in 1..9, do: value
  def level_from_string(_), do: nil

  @impl true
  def features do
    %{
      code: "zh",
      label: "Chinese",
      locale: "zh-CN",
      reading_aid: true,
      reading_aid_label: "Pinyin",
      reading_aid_modes: ~w(off smart full),
      tones: true,
      tone_colors: true,
      tone_guesser: true,
      number_games: true,
      listening_game: true,
      custom_stories: true,
      car_mode: true,
      assessment: true
    }
  end

  @impl true
  def speech do
    %{
      locale: "zh-CN",
      default_word_voice: Speech.default_voice(),
      female_voices: Speech.voices_for_gender(:female),
      male_voices: Speech.voices_for_gender(:male),
      voices: Speech.voices(),
      english_voice: Speech.default_english_voice()
    }
  end

  @impl true
  def prompt_pack, do: Prompts

  @impl true
  def validator, do: Validator

  @impl true
  def tokenizer, do: Tokenizer

  @impl true
  def data do
    %{
      code: "zh",
      dictionary_path: "priv/data/hsk_words.json",
      dictionary_priv_relative: "data/hsk_words.json",
      manifest_path: "priv/repo/seed_data/stories.json",
      manifest_priv_relative: "repo/seed_data/stories.json",
      storage_prefix: "seed",
      slug_prefix: "hsk",
      level_system: "hsk"
    }
  end
end
