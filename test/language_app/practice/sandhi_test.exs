defmodule LanguageApp.Practice.SandhiTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Practice.Sandhi

  defp tones(result), do: Enum.map(result.syllables, & &1.surface_tone)
  defp accepts(result), do: Enum.map(result.syllables, & &1.accept_set)
  defp rules(result), do: Enum.map(result.syllables, & &1.rule_fired)

  test "returns an empty result for empty input" do
    assert Sandhi.surface([], []) == %{syllables: [], notes: []}
  end

  test "raises on length mismatch or invalid tones" do
    assert_raise ArgumentError, fn -> Sandhi.surface(["你"], [3, 3]) end
    assert_raise ArgumentError, fn -> Sandhi.surface(["你"], [9]) end
  end

  describe "third-tone sandhi" do
    test "你好: T3+T3 → T2+T3 with accept set [2, 3]" do
      result = Sandhi.surface(["你", "好"], [3, 3])

      assert tones(result) == [2, 3]
      assert accepts(result) == [[2, 3], [3]]
      assert rules(result) == ["t3_t3", nil]

      assert result.notes == ["Third-tone sandhi: 你好 (3-3 → 2-3)"]

      [you, hao] = result.syllables
      assert you.index == 0
      assert you.hanzi == "你"
      assert you.citation_tone == 3
      assert you.surface_tone == 2
      assert you.accept_labels == ["rising (T2) · surface (t3_t3)", "low/dipping (T3) · citation"]
      assert hao.accept_labels == ["low/dipping (T3)"]
    end

    test "3+ T3 chains use left-to-right surface and accept both 2-2-3 and 3-2-3" do
      for hanzi <- [["纸", "老", "虎"], ["保", "管", "好"], ["老", "保", "管"]] do
        result = Sandhi.surface(hanzi, [3, 3, 3])

        assert tones(result) == [2, 2, 3]
        assert accepts(result) == [[2, 3], [2, 3], [3]]
        assert rules(result) == ["t3_chain", "t3_chain", nil]
        assert [note] = result.notes
        assert note =~ "Third-tone sandhi"
        assert note =~ "3-3-3 → 2-2-3"

        [s0, s1, s2] = result.syllables
        assert 2 in s0.accept_set and 3 in s0.accept_set
        assert 2 in s1.accept_set and 3 in s1.accept_set
        assert s2.accept_set == [3]

        # Both documented groupings are accepted:
        assert 3 in s0.accept_set and 2 in s1.accept_set and 3 in s2.accept_set
        assert 2 in s0.accept_set and 2 in s1.accept_set and 3 in s2.accept_set
      end
    end

    test "segments select the grouping and block sandhi across boundaries" do
      segmented =
        Sandhi.surface(["纸", "老", "虎"], [3, 3, 3], segments: [0..0, 1..2])

      assert tones(segmented) == [3, 2, 3]
      assert segmented.notes == ["Third-tone sandhi: 老虎 (3-3 → 2-3)"]

      segmented_tuples =
        Sandhi.surface(["老", "保", "管"], [3, 3, 3], segments: [{0, 1}, {1, 3}])

      assert tones(segmented_tuples) == [3, 2, 3]

      phrase_break =
        Sandhi.surface(["很", "好", "你"], [3, 3, 3], segments: [[0, 1], [2]])

      assert tones(phrase_break) == [2, 3, 3]
      assert accepts(phrase_break) == [[2, 3], [3], [3]]
      assert phrase_break.notes == ["Third-tone sandhi: 很好 (3-3 → 2-3)"]
    end

    test "half-third non-final T3 stays in the T3 accept category" do
      result = Sandhi.surface(["老", "师"], [3, 1])

      assert tones(result) == [3, 1]
      assert accepts(result) == [[3], [1]]
      assert rules(result) == [nil, nil]
      assert result.notes == []
    end
  end

  test "erhua 儿 accepts both its er2 target and neutral 5" do
    er2 = Sandhi.surface(["一", "点", "儿"], [1, 3, 2])
    er_syllable = Enum.at(er2.syllables, 2)

    assert er_syllable.surface_tone == 2
    assert er_syllable.accept_set == [2, 5]
    assert er_syllable.rule_fired == "erhua"

    legacy = Sandhi.surface(["儿"], [5]).syllables |> hd()
    assert legacy.surface_tone == 5
    assert legacy.accept_set == [5, 2]
    assert legacy.rule_fired == "erhua"
  end

  test "phrase_segments splits Hanzi text at punctuation and whitespace" do
    assert Sandhi.phrase_segments("你好，我们一起学习吧。") == [{0, 2}, {2, 9}]
    assert Sandhi.phrase_segments("你好世界") == [{0, 4}]
    assert Sandhi.phrase_segments("你 好") == [{0, 1}, {1, 2}]
    assert Sandhi.phrase_segments("你好！？世界") == [{0, 2}, {2, 4}]
    assert Sandhi.phrase_segments("！？ 123") == []
    assert Sandhi.phrase_segments(nil) == []
  end

  test "segments from phrase_segments prevent T3 sandhi across punctuation" do
    text = "你好，我们一起学习吧。"
    hanzi = String.graphemes(text) |> Enum.filter(&Regex.match?(~r/^\p{Han}$/u, &1))
    tones = [3, 3, 3, 5, 4, 3, 2, 2, 5]

    result = Sandhi.surface(hanzi, tones, segments: Sandhi.phrase_segments(text))

    assert Enum.map(result.syllables, & &1.surface_tone) == [2, 3, 3, 5, 4, 3, 2, 2, 5]

    assert result.notes == [
             "Third-tone sandhi: 你好 (3-3 → 2-3)",
             "一 sandhi: 一起 (1-3 → 4-3)"
           ]
  end

  describe "不 sandhi" do
    test "不 before T4 becomes T2 and accepts citation T4" do
      result = Sandhi.surface(["不", "是"], [4, 4])

      assert tones(result) == [2, 4]
      assert accepts(result) == [[2, 4], [4]]
      assert rules(result) == ["bu_before_t4", nil]
      assert result.notes == ["不 sandhi: 不是 (4-4 → 2-4)"]
    end

    test "不 before non-T4 stays T4" do
      result = Sandhi.surface(["不", "好"], [4, 3])

      assert tones(result) == [4, 3]
      assert accepts(result) == [[4], [3]]
      assert rules(result) == [nil, nil]
      assert result.notes == []
    end

    test "不 in A-not-A accepts neutral or bú" do
      result = Sandhi.surface(["是", "不", "是"], [4, 4, 4])

      assert Enum.at(tones(result), 1) == 4
      assert Enum.at(accepts(result), 1) == [4, 2, 5]
      assert Enum.at(rules(result), 1) == "bu_reduplication_optional"
      assert hd(result.notes) =~ "不 in A-not-A"
    end
  end

  describe "一 sandhi" do
    test "一起 and 一天: yì before non-T4 tones (surface 4, accept [4, 1])" do
      for {hanzi, citation} <- [
            {["一", "起"], [1, 3]},
            {["一", "天"], [1, 1]}
          ] do
        result = Sandhi.surface(hanzi, citation)

        assert tones(result) == [4, citation |> List.last()]
        assert accepts(result) == [[4, 1], [List.last(citation)]]
        assert rules(result) == ["yi_before_non_t4", nil]
        assert hd(result.notes) =~ "一 sandhi"
      end
    end

    test "一个: yí before T4 (surface 2, accept [2, 1])" do
      result = Sandhi.surface(["一", "个"], [1, 4])

      assert tones(result) == [2, 4]
      assert accepts(result) == [[2, 1], [4]]
      assert rules(result) == ["yi_before_t4", nil]
      assert hd(result.notes) =~ "一 sandhi"
    end

    test "一个大意 keeps sandhi on 一 and lowers the T4 in 4-4-4" do
      result = Sandhi.surface(["一", "个", "大", "意"], [1, 4, 4, 4])

      assert Enum.at(tones(result), 0) == 2
      assert Enum.at(accepts(result), 0) == [2, 1]
      assert Enum.at(rules(result), 0) == "yi_before_t4"

      assert Enum.at(tones(result), 2) == 4
      assert Enum.at(accepts(result), 2) == [4, 3]
      assert Enum.at(rules(result), 2) == "t4_lowering"
    end

    test "第一 is ordinal and keeps citation yī" do
      result = Sandhi.surface(["第", "一"], [4, 1])

      assert tones(result) == [4, 1]
      assert accepts(result) == [[4], [1]]
      assert rules(result) == [nil, "yi_ordinal"]
      assert hd(result.notes) =~ "yī"
    end

    test "十一 and 一一 are number contexts and keep citation yī" do
      eleven = Sandhi.surface(["十", "一"], [2, 1])
      assert tones(eleven) == [2, 1]
      assert Enum.at(accepts(eleven), 1) == [1]
      assert Enum.at(rules(eleven), 1) == "yi_number"

      double_one = Sandhi.surface(["一", "一"], [1, 1])
      assert tones(double_one) == [1, 1]
      assert rules(double_one) == ["yi_number", "yi_number"]
      assert accepts(double_one) == [[1], [1]]
    end

    test "final 一 keeps citation yī" do
      result = Sandhi.surface(["第", "二", "十", "一"], [4, 4, 2, 1])
      last = List.last(result.syllables)

      assert last.surface_tone == 1
      assert last.accept_set == [1]
      assert last.rule_fired == "yi_number"
    end

    test "一 in 看一看 optionally neutralises" do
      result = Sandhi.surface(["看", "一", "看"], [4, 1, 4])
      yi = Enum.at(result.syllables, 1)

      assert yi.surface_tone == 5
      assert yi.accept_set == [5, 1]
      assert yi.rule_fired == "yi_reduplication_optional"
      assert hd(result.notes) =~ "一 optional neutral"
    end

    test "context option overrides ordinal/final/number handling" do
      ordinal = Sandhi.surface(["一"], [1], context: %{ordinal: [0]})
      assert ordinal.syllables |> hd() |> Map.get(:rule_fired) == "yi_ordinal"

      final = Sandhi.surface(["一"], [1], context: [final: [0]])
      assert final.syllables |> hd() |> Map.get(:rule_fired) == "yi_final"

      number = Sandhi.surface(["一"], [1], context: %{number_indexes: [0]})
      assert number.syllables |> hd() |> Map.get(:rule_fired) == "yi_number"
    end
  end

  describe "neutral and tonetic contexts" do
    test "妈妈 keeps neutral on the second syllable" do
      result = Sandhi.surface(["妈", "妈"], [1, 5])

      assert tones(result) == [1, 5]
      assert accepts(result) == [[1], [5]]
      assert rules(result) == [nil, nil]
      assert result.notes == []
    end

    test "知道 with optional_neutral accepts neutral 5" do
      result = Sandhi.surface(["知", "道"], [1, 4], optional_neutral: [1])
      dao = Enum.at(result.syllables, 1)

      assert dao.surface_tone == 4
      assert dao.accept_set == [4, 5]
      assert dao.rule_fired == "optional_neutral"
      assert hd(result.notes) =~ "Optional neutral tone"
    end

    test "optional neutral on an already-neutral syllable is a no-op" do
      result = Sandhi.surface(["妈", "妈"], [1, 5], optional_neutral: [1])
      ma = Enum.at(result.syllables, 1)

      assert ma.surface_tone == 5
      assert ma.accept_set == [5]
      assert ma.rule_fired == nil
    end

    test "T2 raising in 1-2-X / 2-2-X accepts T1-like" do
      result = Sandhi.surface(["留", "学", "生"], [2, 2, 1])
      xue = Enum.at(result.syllables, 1)

      assert xue.surface_tone == 2
      assert xue.accept_set == [2, 1]
      assert xue.rule_fired == "t2_raising"
    end

    test "T4 lowering in 3-4-X / 4-4-X accepts mid-level T3" do
      jsj = Sandhi.surface(["计", "算", "机"], [4, 4, 1])
      suan = Enum.at(jsj.syllables, 1)

      assert suan.surface_tone == 4
      assert suan.accept_set == [4, 3]
      assert suan.rule_fired == "t4_lowering"

      gxq = Sandhi.surface(["感", "兴", "趣"], [3, 4, 4])
      xing = Enum.at(gxq.syllables, 1)

      assert xing.surface_tone == 4
      assert xing.accept_set == [4, 3]
      assert xing.rule_fired == "t4_lowering"
    end

    test "accepts :variety option (Taiwan flags deferred)" do
      result = Sandhi.surface(["你", "好"], [3, 3], variety: :taiwan)

      assert tones(result) == [2, 3]
      assert accepts(result) == [[2, 3], [3]]
    end
  end

  test "accept_labels always aligns with accept_set and starts with the surface tone" do
    result = Sandhi.surface(["你", "好"], [3, 3])

    for syllable <- result.syllables do
      assert length(syllable.accept_labels) == length(syllable.accept_set)
      assert syllable.accept_set |> hd() == syllable.surface_tone
    end
  end
end
