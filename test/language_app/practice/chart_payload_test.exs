defmodule LanguageApp.Practice.ChartPayloadTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Practice.{ChartPayload, ReferenceContour}

  defp syllable(index, attrs \\ %{}) do
    Map.merge(
      %{
        index: index,
        hanzi: "你",
        citation_tone: 3,
        surface_tone: 2,
        expected_tone: 3,
        heard_tone: 2,
        policy_outcome: "accepted_variant",
        accept_set: [2, 3],
        start_ms: 200 + index * 300,
        end_ms: 480 + index * 300
      },
      Map.new(attrs)
    )
  end

  test "builds spans, tone targets, duration and defaults" do
    attempt = %{duration_ms: 1000}

    syllables = [
      syllable(0),
      syllable(1, %{
        hanzi: "好",
        citation_tone: 3,
        surface_tone: 3,
        expected_tone: 3,
        heard_tone: 3,
        policy_outcome: "exact",
        accept_set: [3],
        start_ms: 500,
        end_ms: 780
      })
    ]

    payload = ChartPayload.build(attempt, syllables)

    assert payload.duration_ms == 1000
    assert payload.tone_colors == true
    assert payload.reference == nil
    assert payload.y_range == [-8.0, 8.0]

    assert [s0, s1] = payload.spans
    assert s0.index == 0
    assert s0.hanzi == "你"
    assert s0.citation_tone == 3
    assert s0.surface_tone == 2
    assert s0.expected_tone == 3
    assert s0.heard_tone == 2
    assert s0.policy_outcome == "accepted_variant"
    assert s0.start_ms == 200
    assert s0.end_ms == 480
    assert s0.accept_set == [2, 3]
    assert s0.approximate? == false

    assert s1.hanzi == "好"
    assert s1.surface_tone == 3
    assert s1.start_ms == 500
    assert s1.end_ms == 780

    assert Map.keys(payload.expected) |> Enum.sort() == [0, 1]
    assert payload.expected[0].line != []
    assert payload.expected[0].band != []
  end

  test "accepts a syllable map wrapper, custom options and reference contours" do
    contour = %{"points" => [[0, 1.0], [200, 2.0]]}

    payload =
      ChartPayload.build(
        %{duration_ms: 1000},
        %{syllables: [syllable(0)]},
        %ReferenceContour{contour: contour},
        tone_colors: false
      )

    assert payload.tone_colors == false
    assert payload.reference == contour

    assert ChartPayload.build(%{duration_ms: 1000}, [syllable(0)], %{"contour" => contour}).reference ==
             contour

    assert ChartPayload.build(%{duration_ms: 1000}, [syllable(0)], contour).reference == contour

    assert ChartPayload.build(%{duration_ms: 1000}, [syllable(0)], %ReferenceContour{contour: nil}).reference ==
             nil
  end

  test "estimates spans evenly and marks them approximate when spans are missing" do
    syllables = [
      syllable(0, %{start_ms: nil, end_ms: nil}),
      syllable(1, %{start_ms: nil, end_ms: nil}),
      syllable(2, %{start_ms: nil, end_ms: nil})
    ]

    payload = ChartPayload.build(%{duration_ms: 900}, syllables)

    assert payload.duration_ms == 900

    assert Enum.map(payload.spans, &{&1.start_ms, &1.end_ms}) == [
             {0, 300},
             {300, 600},
             {600, 900}
           ]

    assert Enum.all?(payload.spans, &(&1.approximate? == true))
    assert Map.keys(payload.expected) |> Enum.sort() == [0, 1, 2]
  end

  test "falls back for partially invalid spans and marks approximate" do
    syllables = [
      syllable(0),
      syllable(1, %{start_ms: 500, end_ms: 500})
    ]

    payload = ChartPayload.build(%{duration_ms: 800}, syllables)

    assert Enum.map(payload.spans, &{&1.start_ms, &1.end_ms}) == [{0, 400}, {400, 800}]
    assert Enum.all?(payload.spans, &(&1.approximate? == true))
  end

  test "derives duration from spans or syllable count when attempt duration is missing" do
    with_spans =
      ChartPayload.build(%{}, [
        syllable(0, %{start_ms: 100, end_ms: 450}),
        syllable(1, %{start_ms: 500, end_ms: 780})
      ])

    assert with_spans.duration_ms == 780
    assert Enum.map(with_spans.spans, &{&1.start_ms, &1.end_ms}) == [{100, 450}, {500, 780}]
    assert Enum.all?(with_spans.spans, &(&1.approximate? == false))

    without_spans =
      ChartPayload.build(%{}, [
        syllable(0, %{start_ms: nil, end_ms: nil}),
        syllable(1, %{start_ms: nil, end_ms: nil})
      ])

    assert without_spans.duration_ms == 1600
    assert Enum.map(without_spans.spans, &{&1.start_ms, &1.end_ms}) == [{0, 800}, {800, 1600}]
    assert Enum.all?(without_spans.spans, &(&1.approximate? == true))
  end

  test "handles empty and string-keyed syllables" do
    empty = ChartPayload.build(%{duration_ms: 500}, [])
    assert empty.duration_ms == 500
    assert empty.spans == []
    assert empty.expected == %{}

    string_keys = %{
      "index" => 0,
      "hanzi" => "你",
      "citation_tone" => "3",
      "surface_tone" => "2",
      "expected_tone" => "3",
      "heard_tone" => "2",
      "policy_outcome" => "accepted_variant",
      "accept_set" => [2, 3],
      "start_ms" => 100,
      "end_ms" => 400
    }

    assert [span] = ChartPayload.build(%{duration_ms: 500}, [string_keys]).spans
    assert span.index == 0
    assert span.citation_tone == 3
    assert span.surface_tone == 2
    assert span.heard_tone == 2
    assert span.start_ms == 100
    assert span.end_ms == 400
  end
end
