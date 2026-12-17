defmodule LanguageApp.Content.TimingTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Content.Timing
  alias LanguageApp.ContentFixtures

  defp normalize_sample, do: Timing.normalize(ContentFixtures.realistic_timing_payload())

  defp mapped_by_surface do
    tokens = ContentFixtures.tokenize_sample()

    {:ok, %{audio_duration_ms: duration, words: words}} = normalize_sample()
    mapped = Timing.map_tokens(tokens, words, duration)

    # Two "在" tokens exist; index by {surface, char_start}.
    Map.new(mapped, fn token -> {{token.surface, token.char_start}, token} end)
  end

  describe "normalize/1" do
    test "parses the realistic Azure payload and normalizes floats to integer ms" do
      assert {:ok, normalized} = normalize_sample()

      assert normalized.audio_duration_ms == 5016
      assert normalized.voice == "zh-CN-XiaoxiaoNeural"
      assert length(normalized.words) == 10

      first = hd(normalized.words)
      assert first.text == "星期三"
      assert first.char_start == 0
      assert first.char_end == 3
      assert is_integer(first.start_ms)
      assert is_integer(first.end_ms)
      assert first.start_ms == 50
      assert first.end_ms == 613
    end

    test "clamps offsets to the audio duration and guarantees end >= start" do
      payload = %{
        "text" => "你好",
        "audio_duration_ms" => 500,
        "words" => [
          %{
            "text" => "你",
            "offset_ms" => -12.4,
            "duration_ms" => 120,
            "text_offset" => 0,
            "text_length" => 1
          },
          %{
            "text" => "好",
            "offset_ms" => 480,
            "duration_ms" => 200,
            "text_offset" => 1,
            "text_length" => 1
          }
        ]
      }

      assert {:ok, %{audio_duration_ms: 500, words: [w1, w2]}} = Timing.normalize(payload)
      # Negative offset is clamped to 0; raw end (-12.4 + 120 = 107.6) rounds to 108.
      assert w1.start_ms == 0
      assert w1.end_ms == 108
      assert w2.start_ms == 480
      assert w2.end_ms == 500
    end

    test "derives char spans by searching when text_offset is missing or stale" do
      payload = %{
        "text" => "在在学校",
        "audio_duration_ms" => 2000,
        "words" => [
          %{"text" => "在在", "offset_ms" => 0, "duration_ms" => 300},
          %{
            "text" => "学校",
            "offset_ms" => 400,
            "duration_ms" => 300,
            "text_offset" => 99,
            "text_length" => 2
          }
        ]
      }

      assert {:ok, %{words: [w1, w2]}} = Timing.normalize(payload)
      assert {w1.char_start, w1.char_end} == {0, 2}
      assert {w2.char_start, w2.char_end} == {2, 4}
    end

    test "returns errors for invalid payloads" do
      assert {:error, {:missing_field, :audio_duration_ms}} = Timing.normalize(%{})

      assert {:error, :invalid_duration} =
               Timing.normalize(%{"text" => "你好", "audio_duration_ms" => 0, "words" => []})

      assert {:error, {:missing_field, :words}} =
               Timing.normalize(%{"text" => "你好", "audio_duration_ms" => 100, "words" => "nope"})

      assert {:error, :invalid_timings} = Timing.normalize("not a map")
    end
  end

  describe "map_tokens/3" do
    test "maps 1:1 boundaries exactly" do
      by_key = mapped_by_surface()

      assert by_key[{"中午", 3}].start_ms == 625
      assert by_key[{"中午", 3}].end_ms == 1075
      assert by_key[{"学校", 7}].start_ms == 1463
      assert by_key[{"学校", 7}].end_ms == 1950
      assert by_key[{"和", 12}].start_ms == 2650
      assert by_key[{"和", 12}].end_ms == 2775
    end

    test "splits a merged vendor word proportionally by grapheme overlap (星期三 -> 星期 + 三)" do
      by_key = mapped_by_surface()

      # Azure emits one 星期三 boundary: 50..612.5 (562.5 ms). 星期 covers 2/3, 三 1/3.
      assert by_key[{"星期", 0}].start_ms == 50
      assert by_key[{"星期", 0}].end_ms == 425
      assert by_key[{"三", 2}].start_ms == 425
      assert by_key[{"三", 2}].end_ms == 613
    end

    test "maps by character offsets, not string equality, for 小宇 and 吃午饭" do
      by_key = mapped_by_surface()

      # 小宇 (vendor word 10..12, 2237.5..2637.5) -> 小 (1/2) + unknown 宇 (1/2).
      assert by_key[{"小", 10}].start_ms == 2238
      assert by_key[{"小", 10}].end_ms == 2438
      assert by_key[{"宇", 11}].start_ms == 2438
      assert by_key[{"宇", 11}].end_ms == 2638

      # 吃午饭 (18..21, 3825..4437.5) -> 吃 (1/3) + 午饭 (2/3).
      assert by_key[{"吃", 18}].start_ms == 3825
      assert by_key[{"吃", 18}].end_ms == 4029
      assert by_key[{"午饭", 19}].start_ms == 4029
      assert by_key[{"午饭", 19}].end_ms == 4438
    end

    test "distinguishes repeated words by offset (two 在 tokens get different times)" do
      by_key = mapped_by_surface()
      first = by_key[{"在", 6}]
      second = by_key[{"在", 17}]

      assert first.start_ms == 1288
      assert first.end_ms == 1450
      assert second.start_ms == 3675
      assert second.end_ms == 3825
      refute first.start_ms == second.start_ms
    end

    test "all token timings are ordered within the sentence duration" do
      tokens = ContentFixtures.tokenize_sample()
      {:ok, %{audio_duration_ms: duration, words: words}} = normalize_sample()
      mapped = Timing.map_tokens(tokens, words, duration)

      for token <- mapped do
        assert is_integer(token.start_ms)
        assert is_integer(token.end_ms)
        assert token.start_ms >= 0
        assert token.end_ms >= token.start_ms
        assert token.end_ms <= duration
      end

      starts = Enum.map(mapped, & &1.start_ms)
      assert starts == Enum.sort(starts)
    end

    test "fills a token with no overlapping boundary from the surrounding gap" do
      tokens = ContentFixtures.tokenize_sample()
      {:ok, %{audio_duration_ms: duration, words: words}} = normalize_sample()

      # Simulate Azure skipping the 和 boundary (2650..2775).
      words_without_he = Enum.reject(words, &(&1.text == "和"))
      mapped = Timing.map_tokens(tokens, words_without_he, duration)
      he = Enum.find(mapped, &(&1.surface == "和" and &1.char_start == 12))

      # Gap is [end of 小宇 (2638), start of 同学 (2788)].
      assert he.start_ms == 2638
      assert he.end_ms == 2788
    end

    test "allocates multiple gap tokens proportionally, not equally" do
      # Tokens sit in the character gap between the two timed vendor words.
      tokens = [
        %{position: 0, surface: "一", char_start: 2, char_end: 3},
        %{position: 1, surface: "二三", char_start: 3, char_end: 5}
      ]

      words = [
        %{text: "前", char_start: 0, char_end: 1, start_ms: 0, end_ms: 100},
        %{text: "后", char_start: 6, char_end: 7, start_ms: 400, end_ms: 500}
      ]

      mapped = Timing.map_tokens(tokens, words, 500)
      [first, second] = mapped

      # Gap 100..400 (300 ms) split 1:2 by grapheme count (1 char vs 2 chars).
      assert first.start_ms == 100
      assert first.end_ms == 200
      assert second.start_ms == 200
      assert second.end_ms == 400
    end

    test "returns nil timings when there are no usable boundaries" do
      tokens = ContentFixtures.tokenize_sample()
      mapped = Timing.map_tokens(tokens, [], 5016)

      assert Enum.all?(mapped, fn token -> token.start_ms == nil and token.end_ms == nil end)
    end
  end

  describe "sentence_offsets/1" do
    test "computes cumulative offsets starting at zero" do
      assert Timing.sentence_offsets([1000, 1500, 0, 2000]) == [
               %{audio_start_ms: 0, audio_end_ms: 1000},
               %{audio_start_ms: 1000, audio_end_ms: 2500},
               %{audio_start_ms: 2500, audio_end_ms: 2500},
               %{audio_start_ms: 2500, audio_end_ms: 4500}
             ]
    end
  end
end
