defmodule LanguageApp.LanguagesTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Languages
  alias LanguageApp.Languages.{Chinese, French, Russian, Spanish}

  test "registry exposes Chinese, Russian, Spanish, and French with defaults" do
    assert Languages.default() == Chinese
    assert Languages.default_code() == "zh"
    assert Languages.supported?("zh")
    assert Languages.supported?("ru")
    assert Languages.supported?("RU")
    assert Languages.supported?("es")
    assert Languages.supported?("ES")
    assert Languages.supported?("spanish")
    assert Languages.supported?("fr")
    assert Languages.supported?("FR")
    assert Languages.supported?("french")
    refute Languages.supported?("de")
    assert Languages.get("ru") == Russian
    assert Languages.get("es") == Spanish
    assert Languages.get("fr") == French
    assert Languages.get!("zh") == Chinese
    assert_raise ArgumentError, fn -> Languages.get!("xx") end
    assert Languages.code_or_default("ru") == "ru"
    assert Languages.code_or_default("es") == "es"
    assert Languages.code_or_default("fr") == "fr"
    assert Languages.code_or_default(Languages.get!("ru")) == "ru"
    assert Languages.code_or_default(Languages.get!("es")) == "es"
    assert Languages.code_or_default(Languages.get!("zh")) == "zh"
    assert Languages.code_or_default("xx") == "zh"
  end

  test "level schemes and labels" do
    assert Languages.levels(Chinese) == Enum.to_list(1..9)
    assert Languages.levels(Russian) == Enum.to_list(1..6)
    assert Languages.level_label(Chinese, 1) == "HSK 1"
    assert Languages.level_label(Russian, 1) == "A1"
    assert Languages.level_label(Russian, 6) == "C2"
    assert Languages.parse_level(Russian, "A1") == 1
    assert Languages.parse_level(Russian, "b2") == 4
    assert Languages.parse_level(Russian, "5") == 5
    assert Languages.parse_level(Russian, "99") == nil
    assert Languages.parse_level(Chinese, "HSK 3") == 3
    assert Languages.levels(Spanish) == Enum.to_list(1..6)
    assert Languages.level_label(Spanish, 1) == "A1"
    assert Languages.level_label(Spanish, 6) == "C2"
    assert Languages.parse_level(Spanish, "A1") == 1
    assert Languages.parse_level(Spanish, "b2") == 4
    assert Languages.parse_level(Spanish, "5") == 5
    assert Languages.parse_level(Spanish, "C2") == 6
    assert Languages.parse_level(Spanish, "HSK 3") == nil
    assert Languages.parse_level(Spanish, "99") == nil
    assert Languages.levels(French) == Enum.to_list(1..6)
    assert Languages.level_label(French, 1) == "A1"
    assert Languages.level_label(French, 6) == "C2"
    assert Languages.parse_level(French, "A1") == 1
    assert Languages.parse_level(French, "b2") == 4
    assert Languages.parse_level(French, "5") == 5
    assert Languages.parse_level(French, "C2") == 6
    assert Languages.parse_level(French, "HSK 3") == nil
    assert Languages.parse_level(French, "99") == nil
  end

  test "feature capabilities" do
    assert Languages.feature?(Chinese, :tones)
    assert Languages.feature?(Chinese, :assessment)
    refute Languages.feature?(Russian, :tones)
    refute Languages.feature?(Russian, :tone_guesser)
    refute Languages.feature?(Russian, :number_games)
    refute Languages.feature?(Russian, :assessment)
    assert Languages.feature?(Russian, :reading_aid)

    assert Languages.feature?(Spanish, :reading_aid)
    assert Languages.feature?(Spanish, :listening_game)
    assert Languages.feature?(Spanish, :number_games)
    assert Languages.feature?(Spanish, :custom_stories)
    assert Languages.feature?(Spanish, :car_mode)
    refute Languages.feature?(Spanish, :tones)
    refute Languages.feature?(Spanish, :tone_colors)
    refute Languages.feature?(Spanish, :tone_guesser)
    refute Languages.feature?(Spanish, :assessment)

    refute Languages.feature?(French, :reading_aid)
    assert Languages.feature?(French, :listening_game)
    assert Languages.feature?(French, :number_games)
    assert Languages.feature?(French, :custom_stories)
    assert Languages.feature?(French, :car_mode)
    refute Languages.feature?(French, :tones)
    refute Languages.feature?(French, :tone_colors)
    refute Languages.feature?(French, :tone_guesser)
    refute Languages.feature?(French, :assessment)
  end

  test "data paths and speech configs" do
    assert Languages.data(Chinese).manifest_path == "priv/repo/seed_data/stories.json"
    assert Languages.data(Chinese).storage_prefix == "seed"
    assert Languages.data(Russian).dictionary_path == "priv/data/ru/words.json"
    assert Languages.data(Russian).manifest_path == "priv/repo/seed_data/ru/stories.json"
    assert Languages.data(Russian).storage_prefix == "ru/seed"

    assert Languages.speech(Chinese).default_word_voice == "zh-CN-XiaoxiaoNeural"
    assert Languages.speech(Russian).default_word_voice == "ru-RU-SvetlanaNeural"
    assert "ru-RU-DmitryNeural" in Languages.speech(Russian).male_voices

    assert Languages.data(Spanish).dictionary_path == "priv/data/es/words.json"
    assert Languages.data(Spanish).manifest_path == "priv/repo/seed_data/es/stories.json"
    assert Languages.data(Spanish).storage_prefix == "es/seed"
    assert Languages.speech(Spanish).locale == "es-ES"
    assert Languages.speech(Spanish).default_word_voice == "es-ES-ElviraNeural"
    assert "es-ES-AlvaroNeural" in Languages.speech(Spanish).male_voices

    assert Languages.data(French).dictionary_path == "priv/data/fr/words.json"
    assert Languages.data(French).manifest_path == "priv/repo/seed_data/fr/stories.json"
    assert Languages.data(French).storage_prefix == "fr/seed"
    assert Languages.speech(French).locale == "fr-FR"
    assert Languages.speech(French).default_word_voice == "fr-FR-DeniseNeural"
    assert "fr-FR-HenriNeural" in Languages.speech(French).male_voices
    assert "fr-FR-EloiseNeural" in Languages.speech(French).female_voices
  end

  test "normalization aliases and language URL helpers support Spanish" do
    assert Languages.normalize("ES") == "es"
    assert Languages.normalize("es-ES") == "es"
    assert Languages.normalize("spanish") == "es"
    assert Languages.normalize("español") == "es"
    assert Languages.normalize("castellano") == "es"
    assert Languages.normalize("FR") == "fr"
    assert Languages.normalize("fr-FR") == "fr"
    assert Languages.normalize("french") == "fr"
    assert Languages.normalize("français") == "fr"
    assert Languages.normalize("francais") == "fr"
    assert Languages.parse_level("xx", "A1") == nil

    alias LanguageAppWeb.LanguageHelpers

    assert LanguageHelpers.language_prefix(Spanish) == "/es"
    assert LanguageHelpers.language_prefix(Chinese) == ""
    assert LanguageHelpers.route_prefix("/es") == "/es"
    assert LanguageHelpers.route_prefix("/es/vocab") == "/es"
    assert LanguageHelpers.strip_language_prefix("/es/vocab") == "/vocab"
    assert LanguageHelpers.route_language_path("/es", Spanish, "/vocab") == "/es/vocab"
    assert LanguageHelpers.other_language(Chinese) == Russian
    assert LanguageHelpers.other_language(Russian) == Spanish
    assert LanguageHelpers.other_language(Spanish) == French
    assert LanguageHelpers.language_switch_label(Spanish) == "Español"
    assert LanguageHelpers.language_prefix(French) == "/fr"
    assert LanguageHelpers.route_prefix("/fr/vocab") == "/fr"
    assert LanguageHelpers.strip_language_prefix("/fr/vocab") == "/vocab"
    assert LanguageHelpers.route_language_path("/fr", French, "/vocab") == "/fr/vocab"
    assert LanguageHelpers.other_language(French) == Chinese
    assert LanguageHelpers.language_switch_label(French) == "Français"
  end
end
