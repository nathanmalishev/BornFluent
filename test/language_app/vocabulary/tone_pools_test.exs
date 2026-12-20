defmodule LanguageApp.Vocabulary.TonePoolsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Vocabulary.{TonePairs, TonePools}

  test "expert pairs never mix different syllable structures" do
    words = TonePools.words(:expert)

    words
    |> Enum.group_by(&TonePairs.base_pinyin(&1.pinyin))
    |> Enum.each(fn {base, group} ->
      structures = group |> Enum.map(&syllable_structure(&1.pinyin)) |> Enum.uniq()
      assert length(structures) == 1, "mixed syllable structures for #{base}: #{inspect(group)}"
    end)
  end

  test "exposes four ordered difficulty levels with 100 curated words each" do
    assert TonePools.levels() == [:easy, :medium, :hard, :expert]

    for level <- TonePools.levels() do
      meta = TonePools.meta(level)
      words = TonePools.words(level)

      assert meta.key == level
      assert is_binary(meta.label) and meta.label != ""
      assert is_binary(meta.description) and meta.description != ""
      assert meta.word_count == 100
      assert TonePools.word_count(level) == 100
      assert length(words) == 100

      assert length(Enum.uniq_by(words, &{&1.simplified, &1.pinyin})) == 100
      assert Enum.all?(words, &(is_binary(&1.simplified) and is_binary(&1.pinyin)))
    end
  end

  test "each level has enough tone-pair groups for replayable sessions" do
    for level <- TonePools.levels() do
      words = TonePools.words(level)

      pair_groups =
        words
        |> Enum.group_by(&TonePairs.base_pinyin(&1.pinyin))
        |> Enum.count(fn {base, group} ->
          base != "" and
            Enum.any?(group, fn left ->
              Enum.any?(group, fn right ->
                left.simplified != right.simplified and
                  TonePairs.tone_signature(left.pinyin) !=
                    TonePairs.tone_signature(right.pinyin)
              end)
            end)
        end)

      assert pair_groups >= 45
    end
  end

  test "pools are disjoint and normalize/filter entries by level" do
    all_keys =
      Enum.flat_map(TonePools.levels(), fn level ->
        TonePools.words(level)
        |> Enum.map(&{&1.simplified, &1.pinyin})
      end)

    assert length(all_keys) == 400
    assert length(Enum.uniq(all_keys)) == 400

    [word | _] = TonePools.words(:easy)

    entries = [
      %{simplified: word.simplified, pinyin: word.pinyin},
      %{simplified: "无", pinyin: "wú"}
    ]

    assert TonePools.filter_entries(entries, :easy) == [hd(entries)]
    assert TonePools.filter_entries(entries, :expert) == []
    assert TonePools.normalize_level("medium") == :medium
    assert TonePools.normalize_level(:expert) == :expert
    assert TonePools.normalize_level("impossible") == nil
    assert TonePools.valid_level?("easy")
    refute TonePools.valid_level?(:impossible)
  end

  test "easy pool uses T1/T3/T4 anchors while hard includes T2/T3 and expert includes neutral tone" do
    easy_contrasts = TonePools.meta(:easy).tone_contrasts
    hard_contrasts = TonePools.meta(:hard).tone_contrasts
    expert_contrasts = TonePools.meta(:expert).tone_contrasts

    assert Map.has_key?(easy_contrasts, "T1-T4")
    refute Enum.any?(Map.keys(easy_contrasts), &(&1 =~ "T2-T3"))
    assert Map.has_key?(hard_contrasts, "T2-T3")
    assert Map.has_key?(expert_contrasts, "neutral/other")
  end

  defp syllable_structure(pinyin) do
    base =
      pinyin
      |> String.trim()
      |> String.downcase()
      |> TonePairs.base_pinyin()

    separators = Regex.scan(~r/[\s'’\-·]+/, String.downcase(String.trim(pinyin))) |> length()
    vowel_runs = Regex.scan(~r/[aeiouü]+/, base) |> length()
    max(separators + 1, vowel_runs)
  end
end
