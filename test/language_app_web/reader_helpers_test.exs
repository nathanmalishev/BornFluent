defmodule LanguageAppWeb.ReaderHelpersTest do
  use ExUnit.Case, async: true

  alias LanguageAppWeb.ReaderHelpers

  describe "group_segments/1" do
    test "keeps closing punctuation attached to the preceding token" do
      token1 = %{type: :token, token: %{id: 1}, surface: "你好"}
      comma = %{type: :text, text: "，"}
      token2 = %{type: :token, token: %{id: 2}, surface: "世界"}
      full_stop = %{type: :text, text: "。"}

      assert ReaderHelpers.group_segments([token1, comma, token2, full_stop]) == [
               [token1, comma],
               [token2, full_stop]
             ]
    end

    test "leaves whitespace gaps as their own group" do
      token1 = %{type: :token, token: %{id: 1}, surface: "你好"}
      space = %{type: :text, text: " "}
      token2 = %{type: :token, token: %{id: 2}, surface: "世界"}

      assert ReaderHelpers.group_segments([token1, space, token2]) == [
               [token1],
               [space],
               [token2]
             ]
    end

    test "handles a leading punctuation gap without crashing" do
      full_stop = %{type: :text, text: "。"}
      token = %{type: :token, token: %{id: 1}, surface: "好"}

      assert ReaderHelpers.group_segments([full_stop, token]) == [[full_stop], [token]]
    end
  end

  describe "sentence_pause_points/4" do
    test "pauses at every full stop inside a sentence block, in chapter-absolute ms" do
      zh_text = "第一句。第二句！"

      tokens = [
        %{char_start: 0, char_end: 3, start_ms: 0, end_ms: 400, position: 0},
        %{char_start: 4, char_end: 7, start_ms: 1000, end_ms: 1400, position: 1}
      ]

      assert ReaderHelpers.sentence_pause_points(zh_text, tokens, 1000, 3000) == [
               1520,
               2520
             ]
    end

    test "returns per-sentence replay segments starting at the first token after each full stop" do
      zh_text = "第一句。第二句！"

      tokens = [
        %{char_start: 0, char_end: 3, start_ms: 0, end_ms: 400, position: 0},
        %{char_start: 4, char_end: 7, start_ms: 1000, end_ms: 1400, position: 1}
      ]

      assert ReaderHelpers.sentence_pause_segments(zh_text, tokens, 1000, 3000) == [
               %{start_ms: 1000, end_ms: 1520},
               %{start_ms: 2000, end_ms: 2520}
             ]
    end

    test "handles ellipses and closing quotes as part of the sentence-ending punctuation" do
      zh_text = "好……”走。"

      tokens = [
        %{char_start: 0, char_end: 1, start_ms: 0, end_ms: 300, position: 0},
        %{char_start: 4, char_end: 5, start_ms: 700, end_ms: 900, position: 1}
      ]

      assert ReaderHelpers.sentence_pause_points(zh_text, tokens, 0, 2000) == [420, 1020]
    end

    test "falls back to the sentence end when there is no terminal punctuation or token timing" do
      tokens = [%{char_start: 0, char_end: 2, start_ms: 0, end_ms: 500, position: 0}]

      assert ReaderHelpers.sentence_pause_points("没有标点", tokens, 0, 2000) == [620]
      assert ReaderHelpers.sentence_pause_points("没有标点", [], 0, 2000) == [2000]
    end
  end
end
