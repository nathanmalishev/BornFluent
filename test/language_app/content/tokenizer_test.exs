defmodule LanguageApp.Content.TokenizerTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.Tokenizer
  alias LanguageApp.ContentFixtures

  describe "tokenize/2 on the Azure sample sentence" do
    test "segments with longest match, per-char fallback, and exact grapheme offsets" do
      tokens = ContentFixtures.tokenize_sample()
      sentence = ContentFixtures.sample_sentence()

      assert String.length(sentence) == 22

      assert Enum.map(tokens, fn t ->
               {t.surface, t.char_start, t.char_end, t.pinyin, t.hsk_level, t.dictionary_entry_id}
             end) == [
               {"星期", 0, 2, "xīngqī", 1, 1},
               {"三", 2, 3, "sān", 1, 2},
               {"中午", 3, 5, "zhōngwǔ", 1, 3},
               {"在", 6, 7, "zài", 1, 4},
               {"学校", 7, 9, "xuéxiào", 1, 5},
               {"小", 10, 11, "xiǎo", 1, 6},
               {"宇", 11, 12, "", nil, nil},
               {"和", 12, 13, "hé", 1, 7},
               {"同学", 13, 15, "tóngxué", 1, 8},
               {"雨", 15, 16, "yǔ", 1, 9},
               {"涵", 16, 17, "", nil, nil},
               {"在", 17, 18, "zài", 1, 4},
               {"吃", 18, 19, "chī", 1, 10},
               {"午饭", 19, 21, "wǔfàn", 1, 11}
             ]

      # Tokens are numbered 0..n-1 in reading order.
      assert Enum.map(tokens, & &1.position) == Enum.to_list(0..(length(tokens) - 1))

      # Every token slices back to its surface from zh_text (grapheme indices).
      for token <- tokens do
        slice = String.slice(sentence, token.char_start, token.char_end - token.char_start)
        assert slice == token.surface
      end

      # Punctuation is not a token; it is a gap at 5..6, 9..10 and 21..22.
      assert Tokenizer.gaps(sentence, tokens) == [
               {5, 6, "，"},
               {9, 10, "，"},
               {21, 22, "。"}
             ]
    end
  end

  describe "longest match and duplicate handling" do
    test "prefers the longest dictionary word at each position" do
      entries = [
        %{id: 1, simplified: "学", pinyin: "xué", hsk_level: 1, frequency_rank: 1},
        %{id: 2, simplified: "学生", pinyin: "xuéshēng", hsk_level: 1, frequency_rank: 2},
        %{id: 3, simplified: "生", pinyin: "shēng", hsk_level: 3, frequency_rank: 3}
      ]

      index = Tokenizer.build_index(entries)
      tokens = Tokenizer.tokenize("学生学", index)

      assert Enum.map(tokens, &{&1.surface, &1.char_start, &1.char_end}) == [
               {"学生", 0, 2},
               {"学", 2, 3}
             ]
    end

    test "resolves duplicate simplified forms deterministically by level then frequency" do
      entries = [
        %{id: 10, simplified: "好", pinyin: "hào", hsk_level: 4, frequency_rank: 1},
        %{id: 11, simplified: "好", pinyin: "hǎo", hsk_level: 1, frequency_rank: 20},
        %{id: 12, simplified: "好", pinyin: "hǎo", hsk_level: 2, frequency_rank: 20}
      ]

      index = Tokenizer.build_index(entries)
      [token] = Tokenizer.tokenize("好", index)

      assert token.dictionary_entry_id == 11
      assert token.pinyin == "hǎo"
      assert token.hsk_level == 1
    end

    test "supports plain string-keyed maps as entries" do
      entries = [
        %{"id" => 7, "simplified" => "你好", "pinyin" => "nǐ hǎo", "hsk_level" => 1}
      ]

      [token] = Tokenizer.tokenize("你好！", Tokenizer.build_index(entries))
      assert token.surface == "你好"
      assert token.char_start == 0
      assert token.char_end == 2
      assert token.dictionary_entry_id == 7
    end

    test "treats whitespace and ASCII punctuation as gaps" do
      entries = [%{id: 1, simplified: "你", pinyin: "nǐ", hsk_level: 1}]
      tokens = Tokenizer.tokenize("你, 你!", Tokenizer.build_index(entries))

      assert Enum.map(tokens, &{&1.surface, &1.char_start, &1.char_end}) == [
               {"你", 0, 1},
               {"你", 3, 4}
             ]
    end

    test "emits an empty-pinyin unknown token for an unmatched Han character" do
      [token] = Tokenizer.tokenize("龘", Tokenizer.build_index([]))
      assert token.surface == "龘"
      assert token.dictionary_entry_id == nil
      assert token.hsk_level == nil
      assert token.pinyin == ""
      assert token.char_start == 0
      assert token.char_end == 1
    end

    test "empty text returns no tokens" do
      assert Tokenizer.tokenize("", ContentFixtures.sample_index()) == []
      assert Tokenizer.tokenize("，。！", ContentFixtures.sample_index()) == []
    end
  end
end
