defmodule LanguageApp.Content.ValidatorTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.{Tokenizer, Validator}
  alias LanguageApp.ContentFixtures

  defp valid_story, do: ContentFixtures.valid_story()
  defp index, do: ContentFixtures.valid_story_index()

  defp update_sentence(story, chapter_idx, sentence_idx, fun) do
    update_in(
      story,
      ["chapters", Access.at(chapter_idx), "sentences", Access.at(sentence_idx)],
      fun
    )
  end

  defp extra_index do
    Tokenizer.build_index(
      ContentFixtures.valid_story_entries() ++
        [
          ContentFixtures.entry(200, "公园", "gōngyuán", 2),
          ContentFixtures.entry(201, "快乐", "kuàilè", 2),
          ContentFixtures.entry(202, "咖啡", "kāfēi", 3),
          ContentFixtures.entry(203, "邻居", "línjū", 5)
        ]
    )
  end

  test "accepts the valid fixture story and reports stats/tokens" do
    result = Validator.validate(valid_story(), 1, index())

    assert result.valid?
    assert result.errors == []
    assert result.feedback == ""
    assert result.stats.chapters == 3
    assert result.stats.sentences == 12
    assert result.stats.total_tokens > 24
    assert result.stats.max_hsk_level == 1
    assert result.stats.distinct_tokens > 10

    assert [chapter1, chapter2, chapter3] = result.tokens
    assert length(chapter1) == 4
    assert length(chapter2) == 4
    assert length(chapter3) == 4

    [first_sentence_tokens | _] = chapter1
    assert Enum.map(first_sentence_tokens, & &1.surface) == ["今天", "是", "星期", "三"]
    assert Enum.map(first_sentence_tokens, & &1.position) == [0, 1, 2, 3]
    assert Enum.all?(first_sentence_tokens, &(&1.hsk_level == 1))
    assert Enum.all?(first_sentence_tokens, &is_integer(&1.char_start))
  end

  test "rejects missing required fields and non-object stories" do
    story = Map.delete(valid_story(), "title_zh")
    result = Validator.validate(story, 1, index())

    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :missing_field and &1.path == "title_zh"))

    result = Validator.validate("not a map", 1, index())
    refute result.valid?
    assert hd(result.errors).code == :invalid_schema
  end

  test "enforces max_tokens_total and configurable chapter/sentence bounds" do
    too_long = Validator.validate(valid_story(), 1, index(), max_tokens_total: 40)
    refute too_long.valid?
    assert Enum.any?(too_long.errors, &(&1.code == :too_many_tokens_total))
    assert too_long.feedback =~ "maximum is 40"

    assert Validator.validate(valid_story(), 1, index(),
             min_tokens_total: 30,
             max_tokens_total: 60
           ).valid?

    assert Validator.validate(valid_story(), 1, index(),
             min_sentences_per_chapter: 2,
             max_sentences_per_chapter: 4
           ).valid?

    too_many_sentences =
      Validator.validate(valid_story(), 1, index(),
        min_sentences_per_chapter: 2,
        max_sentences_per_chapter: 3
      )

    refute too_many_sentences.valid?
    assert Enum.any?(too_many_sentences.errors, &(&1.code == :invalid_sentence_count))
  end

  test "requires exactly 3 chapters and 4..6 sentences per chapter" do
    story = update_in(valid_story(), ["chapters"], fn chapters -> Enum.take(chapters, 2) end)
    result = Validator.validate(story, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_chapter_count))

    too_few =
      update_in(valid_story(), ["chapters", Access.at(0), "sentences"], fn sentences ->
        Enum.take(sentences, 3)
      end)

    result = Validator.validate(too_few, 1, index())
    refute result.valid?

    assert Enum.any?(
             result.errors,
             &(&1.code == :invalid_sentence_count and &1.path == "chapters[0].sentences")
           )

    seven =
      update_in(valid_story(), ["chapters", Access.at(0), "sentences"], fn sentences ->
        sentences ++
          [
            ContentFixtures.sentence(
              "我们今天去学校。",
              "Wǒmen jīntiān qù xuéxiào.",
              "We go to school today."
            ),
            ContentFixtures.sentence(
              "明天见，老师！",
              "Míngtiān jiàn, lǎoshī!",
              "See you tomorrow, teacher!"
            ),
            ContentFixtures.sentence("我们喝茶。", "Wǒmen hē chá.", "We drink tea.")
          ]
      end)

    result = Validator.validate(seven, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_sentence_count))
  end

  test "flags out-of-level words above the tolerance with the offending word and level in feedback" do
    story =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        %{
          sentence
          | "zh_text" => "今天，我看到邻居。",
            "pinyin" => "Jīntiān, wǒ kàndào línjū.",
            "en_text" => "Today, I saw my neighbor."
        }
      end)

    result = Validator.validate(story, 1, extra_index())

    refute result.valid?

    assert Enum.any?(
             result.errors,
             &(&1.code == :out_of_level and &1.path == "chapters[0].sentences[0]")
           )

    assert result.feedback =~ "邻居"
    assert result.feedback =~ "HSK 5"
    assert result.feedback =~ "HSK 1"
  end

  test "tolerates a few words up to two levels above the target by default" do
    story =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        %{
          sentence
          | "zh_text" => "今天，我去公园。",
            "pinyin" => "Jīntiān, wǒ qù gōngyuán.",
            "en_text" => "Today, I go to the park."
        }
      end)

    result = Validator.validate(story, 1, extra_index())

    assert result.valid?, inspect(result.errors)
    assert result.stats.max_hsk_level == 2
  end

  test "tolerance is bounded by token count and can be disabled" do
    too_many =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        %{
          sentence
          | "zh_text" => "公园公园公园公园公园公园。",
            "pinyin" => "Gōngyuán gōngyuán gōngyuán gōngyuán gōngyuán gōngyuán.",
            "en_text" => "Park park park park park park."
        }
      end)

    result = Validator.validate(too_many, 1, extra_index())
    refute result.valid?
    assert Enum.count(result.errors, &(&1.code == :out_of_level)) == 6

    one_extra =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        %{
          sentence
          | "zh_text" => "今天，我去公园。",
            "pinyin" => "Jīntiān, wǒ qù gōngyuán.",
            "en_text" => "Today, I go to the park."
        }
      end)

    refute Validator.validate(one_extra, 1, extra_index(), max_out_of_level_tokens: 0).valid?
  end

  test "allows words at or below the target level for higher levels" do
    story =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        %{
          sentence
          | "zh_text" => "今天，我去公园。",
            "pinyin" => "Jīntiān, wǒ qù gōngyuán.",
            "en_text" => "Today, I go to the park."
        }
      end)

    assert Validator.validate(story, 2, extra_index()).valid?
    refute Validator.validate(story, 1, extra_index(), max_out_of_level_tokens: 0).valid?
  end

  test "flags unknown tokens (names not in the dictionary)" do
    story =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        %{
          sentence
          | "zh_text" => "小宇在学校。",
            "pinyin" => "Xiǎo Yǔ zài xuéxiào.",
            "en_text" => "Xiaoyu is at school."
        }
      end)

    result = Validator.validate(story, 1, index())

    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :unknown_word and &1.message =~ "宇"))
    assert result.feedback =~ "unknown word"
  end

  test "rejects empty or malformed pinyin and English translations" do
    story =
      valid_story()
      |> update_sentence(0, 0, fn s -> %{s | "pinyin" => ""} end)
      |> update_sentence(0, 1, fn s -> %{s | "en_text" => ""} end)
      |> update_sentence(1, 0, fn s -> %{s | "pinyin" => "jīn tiān 是"} end)
      |> update_sentence(1, 1, fn s -> %{s | "en_text" => "Hello 你好"} end)

    result = Validator.validate(story, 1, index())
    refute result.valid?

    codes = Enum.map(result.errors, & &1.code)
    assert Enum.count(codes, &(&1 == :invalid_pinyin)) == 2
    assert Enum.count(codes, &(&1 == :invalid_en_text)) == 2
  end

  test "rejects latin letters/digits in zh_text and overlong sentences" do
    story =
      update_sentence(valid_story(), 0, 0, fn s ->
        %{s | "zh_text" => "Hello今天。"}
      end)

    result = Validator.validate(story, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_chars))

    long_text = String.duplicate("今天", 45) <> "。"
    story = update_sentence(valid_story(), 0, 0, fn s -> %{s | "zh_text" => long_text} end)
    result = Validator.validate(story, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :too_long_sentence))
  end

  test "enforces minimum tokens per sentence and per story" do
    story = update_sentence(valid_story(), 0, 0, fn s -> %{s | "zh_text" => "好。"} end)
    result = Validator.validate(story, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :too_few_tokens))

    result = Validator.validate(valid_story(), 1, index(), min_tokens_total: 9999)
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :too_few_tokens_total))
  end

  test "accepts a multi-voice dialogue story with role-noun characters" do
    story = ContentFixtures.dialogue_story()
    result = Validator.validate(story, 1, index())

    assert result.valid?, inspect(result.errors)
    assert result.errors == []
    assert result.stats.sentences == 12
  end

  test "rejects proper names and out-of-level words as characters" do
    base = ContentFixtures.dialogue_story()

    name_story =
      base
      |> Map.put("characters", ["小宇"])
      |> update_sentence(0, 1, fn s -> %{s | "speaker" => "小宇"} end)

    result = Validator.validate(name_story, 1, index())
    refute result.valid?

    assert Enum.any?(
             result.errors,
             &(&1.code in [:invalid_character, :unknown_character] and
                 &1.path == "characters[0]" and &1.message =~ "小宇")
           )

    level_story =
      base
      |> Map.put("characters", ["咖啡"])
      |> update_sentence(0, 1, fn s -> %{s | "speaker" => "咖啡"} end)

    result = Validator.validate(level_story, 1, extra_index())
    refute result.valid?

    assert Enum.any?(result.errors, &(&1.code == :out_of_level_character))
  end

  test "accepts compound role nouns like 服务员 when all components are in-level HSK words" do
    index =
      Tokenizer.build_index(
        ContentFixtures.valid_story_entries() ++
          [
            ContentFixtures.entry(204, "服务", "fúwù", 2),
            ContentFixtures.entry(205, "员", "yuán", 3)
          ]
      )

    story =
      ContentFixtures.dialogue_story()
      |> Map.put("characters", [
        %{"name" => "服务员", "gender" => "female"},
        %{"name" => "老师", "gender" => "male"}
      ])
      |> update_sentence(0, 1, fn sentence -> %{sentence | "speaker" => "服务员"} end)

    assert Validator.validate(story, 3, index).valid?

    result = Validator.validate(story, 2, index)
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :out_of_level_character and &1.message =~ "服务员"))
  end

  test "validates explicit character genders and narrator_gender from the story context" do
    base = ContentFixtures.dialogue_story()
    assert Validator.validate(base, 1, index()).valid?

    wrong_role_gender =
      base
      |> Map.put("characters", [
        %{"name" => "妈妈", "gender" => "male"},
        %{"name" => "老师", "gender" => "male"}
      ])

    result = Validator.validate(wrong_role_gender, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :character_gender_mismatch))
    assert result.feedback =~ "妈妈"

    missing_gender =
      base
      |> Map.put("characters", [%{"name" => "妈妈"}, %{"name" => "老师", "gender" => "male"}])

    result = Validator.validate(missing_gender, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_character_gender))

    invalid_gender =
      base
      |> Map.put("characters", [
        %{"name" => "妈妈", "gender" => "female"},
        %{"name" => "老师", "gender" => "unspecified"}
      ])

    result = Validator.validate(invalid_gender, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_character_gender))

    invalid_narrator = Map.put(base, "narrator_gender", "robot")
    result = Validator.validate(invalid_narrator, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_narrator_gender))
  end

  test "validates cast limits, duplicates, reserved narrator and character usage" do
    base = ContentFixtures.dialogue_story()

    duplicate =
      base
      |> Map.put("characters", ["妈妈", "妈妈"])
      |> update_sentence(2, 3, fn s -> %{s | "speaker" => "妈妈"} end)

    result = Validator.validate(duplicate, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :duplicate_character))

    too_many = Map.put(base, "characters", ["妈妈", "老师", "爸爸", "朋友"])
    result = Validator.validate(too_many, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :too_many_characters))

    reserved =
      base
      |> Map.put("characters", ["narrator"])
      |> update_sentence(2, 3, fn s -> %{s | "speaker" => "narrator"} end)

    result = Validator.validate(reserved, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_character))

    unused =
      base
      |> update_sentence(2, 3, fn s -> %{s | "speaker" => "narrator"} end)

    result = Validator.validate(unused, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :unused_character and &1.message =~ "老师"))
  end

  test "validates sentence speakers against the cast" do
    base = ContentFixtures.dialogue_story()

    unknown =
      update_sentence(base, 0, 0, fn s -> %{s | "speaker" => "医生"} end)

    result = Validator.validate(unknown, 1, index())
    refute result.valid?

    assert Enum.any?(
             result.errors,
             &(&1.code == :unknown_speaker and
                 &1.path == "chapters[0].sentences[0].speaker")
           )

    invalid = update_sentence(base, 0, 0, fn s -> Map.put(s, "speaker", 123) end)
    result = Validator.validate(invalid, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_speaker))
  end

  test "reports schema errors for malformed chapters/sentences" do
    story = valid_story() |> Map.put("chapters", ["not a map"])
    result = Validator.validate(story, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_schema))

    story =
      update_in(valid_story(), ["chapters", Access.at(0), "sentences"], fn sentences ->
        ["not a sentence" | tl(sentences)]
      end)

    result = Validator.validate(story, 1, index())
    refute result.valid?
    assert Enum.any?(result.errors, &(&1.code == :invalid_schema))
  end

  test "treats custom target words as an optional word pool and reports coverage stats" do
    # "学校" appears twice, "老师" appears twice, "今天" once, "咖啡" never.
    result =
      Validator.validate(valid_story(), 1, index(), target_words: ["学校", "咖啡"])

    assert result.valid?

    assert result.stats.target_words == %{
             required: 2,
             present: 1,
             missing: ["咖啡"],
             words: ["学校", "咖啡"],
             present_words: ["学校"]
           }

    assert Validator.validate(valid_story(), 1, index(), target_words: ["老师", "今天"]).valid?
  end

  test "counts multi-token target phrases across contiguous sentence tokens" do
    index =
      Tokenizer.build_index(
        ContentFixtures.valid_story_entries() ++
          [
            ContentFixtures.entry(204, "对", "duì", 1),
            ContentFixtures.entry(205, "了", "le", 1)
          ]
      )

    story =
      update_sentence(valid_story(), 0, 0, fn sentence ->
        Map.merge(sentence, %{
          "zh_text" => "对了，今天是星期三。",
          "pinyin" => "Duìle, jīntiān shì xīngqīsān."
        })
      end)

    result = Validator.validate(story, 1, index, target_words: ["对了"])

    assert result.valid?, inspect(result.errors)
    assert result.stats.target_words.present == 1
    assert result.stats.target_words.present_words == ["对了"]
  end

  describe "required_words" do
    test "passes when every required word appears and reports coverage stats" do
      result =
        Validator.validate(valid_story(), 1, index(), required_words: ["学校", "老师"])

      assert result.valid?

      assert result.stats.required_words == %{
               required: 2,
               present: 2,
               missing: [],
               words: ["学校", "老师"],
               present_words: ["学校", "老师"]
             }
    end

    test "accepts required words as maps with simplified/pinyin/definitions" do
      result =
        Validator.validate(valid_story(), 1, index(),
          required_words: [
            %{simplified: "学校", pinyin: "xuéxiào", definitions: ["school"]}
          ]
        )

      assert result.valid?
      assert result.stats.required_words.present == 1
    end

    test "fails with actionable feedback when required words are missing" do
      result =
        Validator.validate(valid_story(), 1, index(), required_words: ["学校", "咖啡", "邻居"])

      refute result.valid?

      assert Enum.any?(
               result.errors,
               &(&1.code == :missing_required_word and &1.message =~ "\"咖啡\"")
             )

      assert Enum.any?(
               result.errors,
               &(&1.code == :missing_required_word and &1.message =~ "\"邻居\"")
             )

      refute Enum.any?(result.errors, &(&1.message =~ "\"学校\""))
      assert result.feedback =~ "missing_required_word"
      assert result.feedback =~ "咖啡"
      assert result.stats.required_words.missing == ["咖啡", "邻居"]
    end

    test "allows missing required words up to max_missing_required_words" do
      result =
        Validator.validate(valid_story(), 1, index(),
          required_words: ["学校", "咖啡"],
          max_missing_required_words: 1
        )

      assert result.valid?
      assert result.stats.required_words.missing == ["咖啡"]
    end
  end
end
