defmodule LanguageApp.Practice.ToneTargetsTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Practice.ToneTargets

  defp span(index, surface_tone, citation_tone, accept_set) do
    %{
      index: index,
      hanzi: "你",
      start_ms: index * 400,
      end_ms: index * 400 + 400,
      surface_tone: surface_tone,
      citation_tone: citation_tone,
      accept_set: accept_set
    }
  end

  test "returns an empty expected map for nil/empty input" do
    assert ToneTargets.build(nil) == %{expected: %{}, y_range: [-8.0, 8.0]}
    assert ToneTargets.build([]) == %{expected: %{}, y_range: [-8.0, 8.0]}
  end

  test "builds line/band shapes per syllable keyed by index with valid fractions" do
    result =
      ToneTargets.build([
        span(0, 2, 3, [2, 3]),
        span(1, 3, 3, [3])
      ])

    assert result.y_range == [-8.0, 8.0]
    assert Map.keys(result.expected) |> Enum.sort() == [0, 1]

    for {_index, target} <- result.expected do
      [first_frac, _first_value] = hd(target.line)
      assert first_frac == 0.0
      assert List.last(target.line) |> hd() == 1.0
      assert length(target.band) == length(target.line)

      for {[frac, value], [band_frac, lo, hi]} <- Enum.zip(target.line, target.band) do
        assert frac == band_frac
        assert frac >= 0.0 and frac <= 1.0
        assert lo <= value and value <= hi
        assert lo >= -8.0 and hi <= 8.0
      end
    end
  end

  test "uses surface_tone: sandhi T2 is a relaxed lower rise, T4 uses falling shape" do
    sandhi_t2 = ToneTargets.build([span(0, 2, 3, [2, 3])]).expected[0]
    normal_t2 = ToneTargets.build([span(0, 2, 2, [2])]).expected[0]
    t4 = ToneTargets.build([span(0, 4, 3, [4])]).expected[0]

    assert List.last(sandhi_t2.line) |> Enum.at(1) < List.last(normal_t2.line) |> Enum.at(1)
    assert List.last(sandhi_t2.line) |> Enum.at(1) < 3.0
    assert List.last(normal_t2.line) |> Enum.at(1) > 3.0

    assert hd(t4.line) |> Enum.at(1) > 3.0
    assert List.last(t4.line) |> Enum.at(1) < -2.5
  end

  test "T1 is high level, T5 neutral short mid/low" do
    t1 = ToneTargets.build([span(0, 1, 1, [1])]).expected[0]
    t5 = ToneTargets.build([span(0, 5, 5, [5])]).expected[0]

    for [_frac, value] <- t1.line do
      assert value >= 3.0
      assert value <= 5.0
    end

    for [_frac, value] <- t5.line do
      assert value >= -3.0
      assert value <= 0.0
    end
  end

  test "T3 non-final is low-flat; phrase-final T3 has optional rise band" do
    non_final = ToneTargets.build([span(0, 3, 3, [3]), span(1, 1, 1, [1])]).expected[0]
    final = ToneTargets.build([span(0, 1, 1, [1]), span(1, 3, 3, [3])]).expected[1]

    for [_frac, value] <- non_final.line do
      assert value < -2.0
    end

    [last_frac, last_value] = List.last(final.line)
    [^last_frac, _lo, hi] = List.last(final.band)

    assert last_value < -1.0
    assert hi > last_value + 2.0
  end

  test "accept_set widens the band to cover accepted alternative tones" do
    surface_only = ToneTargets.build([span(0, 2, 2, [2])]).expected[0]

    with_citation =
      ToneTargets.build([span(0, 2, 2, [2, 3])]).expected[0]

    min_lo = fn target -> target.band |> Enum.map(&Enum.at(&1, 1)) |> Enum.min() end

    assert min_lo.(with_citation) < min_lo.(surface_only)

    t4_only = ToneTargets.build([span(0, 4, 4, [4])]).expected[0]
    t4_lowered = ToneTargets.build([span(0, 4, 4, [4, 3])]).expected[0]
    assert min_lo.(t4_lowered) < min_lo.(t4_only)
  end

  test "accepts string-keyed syllable maps and falls back to position for missing index" do
    syllable = %{
      "hanzi" => "好",
      "surface_tone" => 1,
      "citation_tone" => 1,
      "accept_set" => [1]
    }

    result = ToneTargets.build([syllable])
    assert Map.has_key?(result.expected, 0)
    assert result.expected[0].line == [[0.0, 4.0], [0.5, 4.2], [1.0, 4.0]]
  end
end
