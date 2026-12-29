defmodule LanguageApp.LanguagesTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Languages
  alias LanguageApp.Languages.{Chinese, Russian}

  test "registry exposes Chinese and Russian with defaults" do
    assert Languages.default() == Chinese
    assert Languages.default_code() == "zh"
    assert Languages.supported?("zh")
    assert Languages.supported?("ru")
    assert Languages.supported?("RU")
    refute Languages.supported?("fr")
    assert Languages.get("ru") == Russian
    assert Languages.get!("zh") == Chinese
    assert_raise ArgumentError, fn -> Languages.get!("xx") end
    assert Languages.code_or_default("ru") == "ru"
    assert Languages.code_or_default(Languages.get!("ru")) == "ru"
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
  end

  test "feature capabilities" do
    assert Languages.feature?(Chinese, :tones)
    assert Languages.feature?(Chinese, :assessment)
    refute Languages.feature?(Russian, :tones)
    refute Languages.feature?(Russian, :tone_guesser)
    refute Languages.feature?(Russian, :number_games)
    refute Languages.feature?(Russian, :assessment)
    assert Languages.feature?(Russian, :reading_aid)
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
  end
end
