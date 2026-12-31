defmodule LanguageApp.Content.TokenizerLanguageTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.Tokenizer
  alias LanguageApp.Vocabulary

  defp insert_entry(simplified, pinyin, level, language \\ "zh") do
    {:ok, _} =
      Vocabulary.create_dictionary_entry(%{
        language_code: language,
        simplified: simplified,
        traditional: simplified,
        pinyin: pinyin,
        definitions: ["test gloss"],
        hsk_level: level,
        frequency_rank: 5000
      })
  end

  test "load_index filters by language and hsk_level cutoff" do
    insert_entry("你好", "nǐhǎo", 1)
    insert_entry("привет", "privet", 1, "ru")
    insert_entry("我", "wǒ", 1)
    insert_entry("不", "bù", 1)
    insert_entry("知道", "zhīdào", 2)
    insert_entry("不知", "bùzhī", 7)

    zh_index = Tokenizer.load_index(language: "zh")
    assert Map.has_key?(zh_index.by_simplified, "你好")
    refute Map.has_key?(zh_index.by_simplified, "привет")

    # Full index longest-match picks HSK 7 不知; a level-scoped index excludes
    # it so the common HSK 1-2 phrase segments as 不 + 知道 instead.
    assert Enum.map(Tokenizer.tokenize("我不知道。", zh_index), & &1.surface) == [
             "我",
             "不知",
             "道"
           ]

    scoped = Tokenizer.load_index(language: "zh", hsk_level: 4)
    assert Enum.map(Tokenizer.tokenize("我不知道。", scoped), & &1.surface) == ["我", "不", "知道"]
  end
end
