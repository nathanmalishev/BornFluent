defmodule LanguageApp.ContentFixtures do
  @moduledoc """
  Shared fixtures for content pipeline tests (tokenizer, timing, validator,
  pipeline, workers). Loaded explicitly by the test files in this directory so
  the existing `test/support/fixtures.ex` stays untouched.
  """

  alias LanguageApp.Content.Tokenizer

  @sample_sentence "星期三中午，在学校，小宇和同学雨涵在吃午饭。"

  def sample_sentence, do: @sample_sentence

  @doc "Small in-memory dictionary matching the Azure sample sentence."
  def sample_dictionary_entries do
    [
      %{id: 1, simplified: "星期", pinyin: "xīngqī", hsk_level: 1, frequency_rank: 1956},
      %{id: 2, simplified: "三", pinyin: "sān", hsk_level: 1, frequency_rank: 233},
      %{id: 3, simplified: "中午", pinyin: "zhōngwǔ", hsk_level: 1, frequency_rank: 2600},
      %{id: 4, simplified: "在", pinyin: "zài", hsk_level: 1, frequency_rank: 5},
      %{id: 5, simplified: "学校", pinyin: "xuéxiào", hsk_level: 1, frequency_rank: 430},
      %{id: 6, simplified: "小", pinyin: "xiǎo", hsk_level: 1, frequency_rank: 100},
      %{id: 7, simplified: "和", pinyin: "hé", hsk_level: 1, frequency_rank: 19},
      %{id: 8, simplified: "同学", pinyin: "tóngxué", hsk_level: 1, frequency_rank: 1828},
      %{id: 9, simplified: "雨", pinyin: "yǔ", hsk_level: 1, frequency_rank: 1929},
      %{id: 10, simplified: "吃", pinyin: "chī", hsk_level: 1, frequency_rank: 142},
      %{id: 11, simplified: "午饭", pinyin: "wǔfàn", hsk_level: 1, frequency_rank: 4986}
    ]
  end

  def sample_index, do: Tokenizer.build_index(sample_dictionary_entries())

  def tokenize_sample, do: Tokenizer.tokenize(sample_sentence(), sample_index())

  @doc "Realistic Azure timing payload from scripts/README_AZURE_TTS.md."
  def realistic_timing_payload do
    %{
      "schema_version" => 1,
      "provider" => "azure",
      "voice" => "zh-CN-XiaoxiaoNeural",
      "audio_format" => "audio-24khz-48kbitrate-mono-mp3",
      "text" => @sample_sentence,
      "audio_file" => "timings.mp3",
      "audio_duration_ms" => 5016,
      "words" => [
        word("星期三", 50, 562.5, 0, 3),
        word("中午", 625, 450, 3, 2),
        word("在", 1287.5, 162.5, 6, 1),
        word("学校", 1462.5, 487.5, 7, 2),
        word("小宇", 2237.5, 400, 10, 2),
        word("和", 2650, 125, 12, 1),
        word("同学", 2787.5, 375, 13, 2),
        word("雨涵", 3175, 475, 15, 2),
        word("在", 3675, 150, 17, 1),
        word("吃午饭", 3825, 612.5, 18, 3)
      ]
    }
  end

  def word(text, offset_ms, duration_ms, text_offset, text_length) do
    %{
      "text" => text,
      "offset_ms" => offset_ms,
      "duration_ms" => duration_ms,
      "text_offset" => text_offset,
      "text_length" => text_length
    }
  end

  @doc """
  A valid HSK 1 story using only words from `sample_dictionary_entries/0`
  plus `是`, `一`, `天`, `很`, `好`, `我们`, `的`, `朋友`, `去`, `上`, `学`,
  `他`, `她` (adds them to the test dictionary).
  """
  def valid_story do
    %{
      "title_zh" => "在学校的一天",
      "title_en" => "A Day at School",
      "description" => "A short HSK 1 story about a school day.",
      "chapters" => [
        %{
          "title_zh" => "早上",
          "title_en" => "Morning",
          "sentences" => [
            sentence("今天是星期三。", "Jīntiān shì xīngqīsān.", "Today is Wednesday."),
            sentence("早上，我去学校。", "Zǎoshang, wǒ qù xuéxiào.", "In the morning, I go to school."),
            sentence(
              "在学校，我看到老师和同学。",
              "Zài xuéxiào, wǒ kàndào lǎoshī hé tóngxué.",
              "At school, I see my teacher and classmates."
            ),
            sentence("我们都很高兴。", "Wǒmen dōu hěn gāoxìng.", "We are all very happy.")
          ]
        },
        %{
          "title_zh" => "中午",
          "title_en" => "Noon",
          "sentences" => [
            sentence(
              "中午，我们去吃午饭。",
              "Zhōngwǔ, wǒmen qù chī wǔfàn.",
              "At noon, we go to eat lunch."
            ),
            sentence("午饭很好吃。", "Wǔfàn hěn hǎochī.", "Lunch is very delicious."),
            sentence("同学和我说话。", "Tóngxué hé wǒ shuōhuà.", "My classmate talks with me."),
            sentence("我们喝茶，喝水。", "Wǒmen hē chá, hē shuǐ.", "We drink tea and water.")
          ]
        },
        %{
          "title_zh" => "晚上",
          "title_en" => "Evening",
          "sentences" => [
            sentence("晚上，我回家。", "Wǎnshang, wǒ huíjiā.", "In the evening, I go home."),
            sentence("妈妈和爸爸在家。", "Māma hé bàba zài jiā.", "Mom and dad are at home."),
            sentence("我读书，写字。", "Wǒ dúshū, xiězì.", "I read books and write characters."),
            sentence("明天见，老师！", "Míngtiān jiàn, lǎoshī!", "See you tomorrow, teacher!")
          ]
        }
      ]
    }
  end

  def sentence(zh, pinyin, en, speaker \\ "narrator") do
    %{"speaker" => speaker, "zh_text" => zh, "pinyin" => pinyin, "en_text" => en}
  end

  @doc """
  A valid multi-voice HSK 1 dialogue story: narrator plus `妈妈` and `老师`
  role-noun characters, each speaking at least once.
  """
  def dialogue_story do
    valid_story()
    |> Map.put("narrator_gender", "female")
    |> Map.put("characters", [
      %{"name" => "妈妈", "gender" => "female"},
      %{"name" => "老师", "gender" => "male"}
    ])
    |> update_in(["chapters", Access.at(0), "sentences", Access.at(1)], fn _sentence ->
      sentence(
        "早上，我在家。",
        "Zǎoshang, wǒ zài jiā.",
        "In the morning, I am at home.",
        "妈妈"
      )
    end)
    |> update_in(["chapters", Access.at(2), "sentences", Access.at(3)], fn _sentence ->
      sentence("明天见！", "Míngtiān jiàn!", "See you tomorrow!", "老师")
    end)
  end

  @doc """
  Dictionary entries needed for `valid_story/0` plus the sample sentence.
  Each entry is a plain map suitable for `Tokenizer.build_index/1`. IDs are
  stable test IDs (not database IDs) unless persisted by a helper.
  """
  def valid_story_entries do
    (sample_dictionary_entries() ++
       [
         entry(101, "今天", "jīntiān", 1),
         entry(102, "是", "shì", 1),
         entry(103, "早上", "zǎoshang", 1),
         entry(104, "我", "wǒ", 1),
         entry(105, "去", "qù", 1),
         entry(106, "看到", "kàndào", 1),
         entry(107, "老师", "lǎoshī", 1),
         entry(108, "我们", "wǒmen", 1),
         entry(109, "都", "dōu", 1),
         entry(110, "很", "hěn", 1),
         entry(111, "高兴", "gāoxìng", 1),
         entry(112, "午饭", "wǔfàn", 1),
         entry(113, "好吃", "hǎochī", 1),
         entry(114, "说话", "shuōhuà", 1),
         entry(116, "喝", "hē", 1),
         entry(117, "茶", "chá", 1),
         entry(118, "水", "shuǐ", 1),
         entry(119, "晚上", "wǎnshang", 1),
         entry(120, "回家", "huíjiā", 1),
         entry(121, "妈妈", "māma", 1),
         entry(122, "爸爸", "bàba", 1),
         entry(123, "家", "jiā", 1),
         entry(124, "读", "dú", 1),
         entry(125, "书", "shū", 1),
         entry(126, "写", "xiě", 1),
         entry(127, "字", "zì", 1),
         entry(128, "明天", "míngtiān", 1),
         entry(129, "见", "jiàn", 1),
         entry(130, "天", "tiān", 1),
         entry(131, "一", "yī", 1)
       ])
    |> Enum.uniq_by(&{&1.simplified, &1.pinyin})
  end

  def entry(id, simplified, pinyin, hsk_level) do
    %{id: id, simplified: simplified, pinyin: pinyin, hsk_level: hsk_level, frequency_rank: id}
  end

  def valid_story_index, do: Tokenizer.build_index(valid_story_entries())

  @doc """
  Inserts the valid-story dictionary entries plus extra HSK 2/3 test words into
  the database for pipeline/worker tests. Returns `:ok`.
  """
  def insert_test_dictionary! do
    alias LanguageApp.Vocabulary

    for entry <- valid_story_entries() do
      {:ok, _} =
        Vocabulary.create_dictionary_entry(%{
          simplified: entry.simplified,
          traditional: entry.simplified,
          pinyin: entry.pinyin,
          definitions: ["test gloss"],
          hsk_level: entry.hsk_level,
          frequency_rank: entry.frequency_rank
        })
    end

    for {simplified, pinyin, level} <- [
          {"公园", "gōngyuán", 2},
          {"咖啡", "kāfēi", 3},
          {"邻居", "línjū", 5},
          {"对", "duì", 1},
          {"了", "le", 1},
          {"会", "huì", 1},
          {"话", "huà", 1}
        ] do
      {:ok, _} =
        Vocabulary.create_dictionary_entry(%{
          simplified: simplified,
          traditional: simplified,
          pinyin: pinyin,
          definitions: ["test gloss"],
          hsk_level: level,
          frequency_rank: 5000
        })
    end

    :ok
  end
end
