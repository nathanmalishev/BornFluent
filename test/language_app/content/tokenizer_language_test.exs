defmodule LanguageApp.Content.TokenizerLanguageTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.Tokenizer
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.DictionaryForm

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

  test "Spanish index resolves accented headwords and inflected forms without mixing languages" do
    insert_entry("hablar", "hablár", 1, "es")
    insert_entry("hola", "hola", 1, "es")
    insert_entry("你好", "nǐhǎo", 1)

    hablar =
      Repo.get_by!(LanguageApp.Vocabulary.DictionaryEntry,
        language_code: "es",
        simplified: "hablar"
      )

    Repo.insert!(%DictionaryForm{
      language_code: "es",
      dictionary_entry_id: hablar.id,
      surface: "hablo",
      normalized: "hablo",
      reading: "háblo"
    })

    index = LanguageApp.Content.Tokenizer.Spanish.load_index()
    tokens = LanguageApp.Content.Tokenizer.Spanish.tokenize("¡Hola! Hablo español.", index)

    assert Enum.map(tokens, & &1.surface) == ["Hola", "Hablo", "español"]
    assert hd(tokens).lemma == "hola"
    assert Enum.at(tokens, 1).lemma == "hablar"
    assert Enum.at(tokens, 1).pinyin == "háblo"
    assert Enum.at(tokens, 2).dictionary_entry_id == nil

    refute Map.has_key?(index.by_simplified, "你好")

    refute Map.has_key?(
             LanguageApp.Content.Tokenizer.load_index(language: "es").by_simplified,
             "你好"
           )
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
