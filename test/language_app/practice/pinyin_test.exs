defmodule LanguageApp.Practice.PinyinTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Library.Token
  alias LanguageApp.Practice.Pinyin

  describe "tone-mark and numeric conversions" do
    test "converts full pinyin strings both ways and preserves separators" do
      assert Pinyin.to_numeric("nǐ hǎo") == {:ok, "ni3 hao3"}
      assert Pinyin.to_display("ni3 hao3") == {:ok, "nǐ hǎo"}
      assert Pinyin.to_numeric("nǐhǎo") == {:ok, "ni3 hao3"}
      assert Pinyin.to_display("ni3hao3") == {:ok, "nǐ hǎo"}
      assert Pinyin.to_display("ni3, hao3!") == {:ok, "nǐ, hǎo!"}
      assert Pinyin.to_numeric("nǐ, hǎo!") == {:ok, "ni3, hao3!"}
      assert Pinyin.to_display("wǒ yǒu bàba hé māma.") == {:ok, "wǒ yǒu bà ba hé mā ma."}
    end

    test "handles ü/v/u:, neutral tone and mark placement" do
      assert Pinyin.syllable_to_numeric("lǜ") == "lv4"
      assert Pinyin.syllable_to_display("lv4") == "lǜ"
      assert Pinyin.syllable_to_numeric("nǚ") == "nv3"
      assert Pinyin.syllable_to_display("nv3") == "nǚ"
      assert Pinyin.syllable_to_display("lu:4") == "lǜ"
      assert Pinyin.syllable_to_numeric("lü4") == "lv4"

      assert Pinyin.syllable_to_numeric("ma") == "ma5"
      assert Pinyin.syllable_to_display("ma5") == "ma"

      assert Pinyin.syllable_to_display("liu2") == "liú"
      assert Pinyin.syllable_to_display("gui4") == "guì"
      assert Pinyin.syllable_to_display("ou3") == "ǒu"
      assert Pinyin.syllable_to_display("xie2") == "xié"
      assert Pinyin.syllable_to_display("hao3") == "hǎo"

      assert Pinyin.tone_of("mā") == 1
      assert Pinyin.tone_of("ma") == 5
      assert Pinyin.tone_of("ni3") == 3
      assert Pinyin.apply_tone("ni3", 2) == "ní"
      assert Pinyin.apply_tone("nǐ", 4) == "nì"
      assert Pinyin.apply_tone("diǎnr", 1) == "diānr"
    end

    test "strips punctuation from pinyin" do
      assert Pinyin.strip_punctuation("nǐ hǎo!") == "nǐ hǎo"
      assert Pinyin.strip_punctuation("ni3, hao3…") == "ni3 hao3"
      assert Pinyin.strip_punctuation("xī'ān") == "xī ān"
    end
  end

  describe "split_syllables/2" do
    test "splits concatenated tone-marked and numeric forms" do
      cases = [
        {"nǐhǎo", ["nǐ", "hǎo"]},
        {"àihào", ["ài", "hào"]},
        {"ni3hao3", ["nǐ", "hǎo"]},
        {"nǐ hǎo!", ["nǐ", "hǎo"]},
        {"xī'ān", ["xī", "ān"]},
        {"māma", ["mā", "ma"]},
        {"bàba", ["bà", "ba"]},
        {"zhīdào", ["zhī", "dào"]},
        {"zhīdao", ["zhī", "dao"]},
        {"zhǐlǎohǔ", ["zhǐ", "lǎo", "hǔ"]},
        {"bǎoguǎnhǎo", ["bǎo", "guǎn", "hǎo"]},
        {"lǎobǎoguǎn", ["lǎo", "bǎo", "guǎn"]},
        {"liúxuéshēng", ["liú", "xué", "shēng"]},
        {"jìsuànjī", ["jì", "suàn", "jī"]},
        {"yīdiǎnr", ["yī", "diǎnr"]},
        {"dianr3", ["diǎnr"]},
        {"wǒ yǒu bàba hé māma.", ["wǒ", "yǒu", "bà", "ba", "hé", "mā", "ma"]}
      ]

      for {input, expected} <- cases do
        assert Pinyin.split_syllables(input) == {:ok, expected}, "failed for #{input}"
      end
    end

    test "returns numeric syllables when requested" do
      assert Pinyin.split_syllables("nǐ hǎo", format: :numeric) == {:ok, ["ni3", "hao3"]}
      assert Pinyin.split_syllables("yīdiǎnr", format: :numeric) == {:ok, ["yi1", "dianr3"]}
      assert Pinyin.split_syllables("dianr3") == {:ok, ["diǎnr"]}
    end

    test "returns an error for invalid or unsegmentable pinyin" do
      assert {:error, _reason} = Pinyin.split_syllables("xyz")
      assert {:error, _reason} = Pinyin.to_display("xyz")
    end
  end

  describe "syllables_from_text_and_pinyin/2" do
    test "aligns worked examples with citation pinyin and tones" do
      cases = [
        {"你好", "nǐhǎo", [{"你", "nǐ", 3}, {"好", "hǎo", 3}]},
        {"不是", "bùshì", [{"不", "bù", 4}, {"是", "shì", 4}]},
        {"一起", "yīqǐ", [{"一", "yī", 1}, {"起", "qǐ", 3}]},
        {"一天", "yītiān", [{"一", "yī", 1}, {"天", "tiān", 1}]},
        {"一个", "yīgè", [{"一", "yī", 1}, {"个", "gè", 4}]},
        {"第一", "dìyī", [{"第", "dì", 4}, {"一", "yī", 1}]},
        {"妈妈", "māma", [{"妈", "mā", 1}, {"妈", "ma", 5}]},
        {"知道", "zhīdào", [{"知", "zhī", 1}, {"道", "dào", 4}]},
        {"知道", "zhīdao", [{"知", "zhī", 1}, {"道", "dao", 5}]},
        {"纸老虎", "zhǐlǎohǔ", [{"纸", "zhǐ", 3}, {"老", "lǎo", 3}, {"虎", "hǔ", 3}]},
        {"保管好", "bǎoguǎnhǎo", [{"保", "bǎo", 3}, {"管", "guǎn", 3}, {"好", "hǎo", 3}]},
        {"老保管", "lǎobǎoguǎn", [{"老", "lǎo", 3}, {"保", "bǎo", 3}, {"管", "guǎn", 3}]},
        {"一点儿", "yīdiǎnr", [{"一", "yī", 1}, {"点", "diǎnr", 3}, {"儿", "r", 2}]},
        {"留学生", "liúxuéshēng", [{"留", "liú", 2}, {"学", "xué", 2}, {"生", "shēng", 1}]},
        {"计算机", "jìsuànjī", [{"计", "jì", 4}, {"算", "suàn", 4}, {"机", "jī", 1}]},
        {"你好，世界！", "nǐ hǎo, shì jiè!",
         [{"你", "nǐ", 3}, {"好", "hǎo", 3}, {"世", "shì", 4}, {"界", "jiè", 4}]}
      ]

      for {text, pinyin, expected} <- cases do
        assert {:ok, entries} = Pinyin.syllables_from_text_and_pinyin(text, pinyin)
        assert Enum.map(entries, &{&1.hanzi, &1.citation_pinyin, &1.citation_tone}) == expected
      end
    end

    test "uses the per-entry pinyin for polyphones" do
      assert {:ok, [%{hanzi: "长", citation_pinyin: "zhǎng", citation_tone: 3}]} =
               Pinyin.syllables_from_text_and_pinyin("长", "zhǎng")

      assert {:ok, [%{hanzi: "长", citation_pinyin: "cháng", citation_tone: 2}]} =
               Pinyin.syllables_from_text_and_pinyin("长", "cháng")

      assert {:ok, [%{hanzi: "重", citation_tone: 4}, %{hanzi: "重", citation_tone: 2}]} =
               Pinyin.syllables_from_text_and_pinyin("重重", "zhòngchóng")
    end

    test "returns an error instead of guessing on mismatch or invalid pinyin" do
      assert {:error, {:syllable_mismatch, 2, 1}} =
               Pinyin.syllables_from_text_and_pinyin("你好", "nǐ")

      assert {:error, {:syllable_mismatch, 3, 2}} =
               Pinyin.syllables_from_text_and_pinyin("一点儿", "yī diǎn")

      assert {:error, _reason} = Pinyin.syllables_from_text_and_pinyin("你好", "xyz")
      assert {:ok, []} = Pinyin.syllables_from_text_and_pinyin("！？", "")
    end
  end

  describe "citation_tones_from_tokens/1" do
    test "aligns token surfaces using char offsets and preserves order" do
      tokens = [
        %{surface: "世界", pinyin: "shìjiè", char_start: 3, char_end: 5, position: 1},
        %{surface: "你好", pinyin: "nǐ hǎo", char_start: 0, char_end: 2, position: 0}
      ]

      assert {:ok, entries} = Pinyin.citation_tones_from_tokens(tokens)

      assert Enum.map(entries, &{&1.hanzi, &1.citation_pinyin, &1.citation_tone}) == [
               {"你", "nǐ", 3},
               {"好", "hǎo", 3},
               {"世", "shì", 4},
               {"界", "jiè", 4}
             ]
    end

    test "accepts Token structs and per-entry polyphone pinyin" do
      tokens = [
        %Token{surface: "长大", pinyin: "zhǎngdà", char_start: 0, char_end: 2, position: 0},
        %Token{surface: "长江", pinyin: "chángjiāng", char_start: 2, char_end: 4, position: 1}
      ]

      assert {:ok, entries} = Pinyin.citation_tones_from_tokens(tokens)

      assert Enum.map(entries, &{&1.hanzi, &1.citation_tone}) == [
               {"长", 3},
               {"大", 4},
               {"长", 2},
               {"江", 1}
             ]
    end

    test "handles word-level neutral tones and erhua tokens" do
      tokens = [
        %{surface: "妈妈", pinyin: "māma", char_start: 0, char_end: 2},
        %{surface: "一点儿", pinyin: "yīdiǎnr", char_start: 3, char_end: 6}
      ]

      assert {:ok, entries} = Pinyin.citation_tones_from_tokens(tokens)

      assert Enum.map(entries, &{&1.hanzi, &1.citation_pinyin, &1.citation_tone}) == [
               {"妈", "mā", 1},
               {"妈", "ma", 5},
               {"一", "yī", 1},
               {"点", "diǎnr", 3},
               {"儿", "r", 2}
             ]
    end

    test "returns errors for missing pinyin, misalignment and invalid offsets" do
      assert {:error, {:missing_pinyin, "你好"}} =
               Pinyin.citation_tones_from_tokens([
                 %{surface: "你好", pinyin: "", char_start: 0, char_end: 2}
               ])

      assert {:error, {:token_alignment_failed, "你好", {:syllable_mismatch, 2, 1}}} =
               Pinyin.citation_tones_from_tokens([
                 %{surface: "你好", pinyin: "nǐ", char_start: 0, char_end: 2}
               ])

      assert {:error, {:invalid_token_offsets, "你好", 3, 1}} =
               Pinyin.citation_tones_from_tokens([
                 %{surface: "你好", pinyin: "nǐhǎo", char_start: 3, char_end: 1}
               ])

      assert {:error, {:invalid_token_offsets, "你好", 0, 3}} =
               Pinyin.citation_tones_from_tokens([
                 %{surface: "你好", pinyin: "nǐhǎo", char_start: 0, char_end: 3}
               ])

      assert {:error, :invalid_tokens} = Pinyin.citation_tones_from_tokens(:not_a_list)
    end
  end
end
