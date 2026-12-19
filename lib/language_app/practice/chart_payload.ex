defmodule LanguageApp.Practice.ChartPayload do
  @moduledoc """
  Builds the payload pushed to the `.PitchChart` hook (and embedded initially
  in `#practice-chart[data-chart]`).

  Shape:

      %{
        duration_ms: non_neg_integer(),
        spans: [
          %{index, hanzi, citation_tone, surface_tone, expected_tone, heard_tone,
            policy_outcome, start_ms, end_ms, accept_set, approximate?}
        ],
        expected: ToneTargets.expected,
        y_range: [-8.0, 8.0],
        reference: contour_or_nil,
        tone_colors: boolean()
      }

  Spans prefer TonePerfect `span_ms`/syllable timings. When any span is missing
  or invalid, spans are estimated evenly by syllable count over `duration_ms`
  for display only and marked `approximate?: true`.
  """

  alias LanguageApp.Practice.ReferenceContour
  alias LanguageApp.Practice.ToneTargets

  @type payload :: %{
          duration_ms: non_neg_integer(),
          spans: [map()],
          expected: map(),
          y_range: [float()],
          reference: term(),
          tone_colors: boolean()
        }

  @doc """
  Builds the chart payload from an attempt (or map with `:duration_ms`),
  syllable results, an optional reference contour row/contour, and options
  (`:tone_colors`, default `true`).
  """
  @spec build(map() | nil, map() | list(), term(), keyword()) :: payload()
  def build(attempt, syllables, reference_contour \\ nil, opts \\ []) do
    syllables = normalize_syllables(syllables)
    raw_spans = normalize_raw_spans(syllables)
    spans_valid? = spans_valid?(raw_spans)
    duration_ms = resolve_duration(attempt, syllables, raw_spans, spans_valid?)
    spans = build_spans(syllables, raw_spans, spans_valid?, duration_ms)
    targets = ToneTargets.build(spans)

    %{
      duration_ms: duration_ms,
      spans: spans,
      expected: targets.expected,
      y_range: targets.y_range,
      reference: extract_reference(reference_contour),
      tone_colors: Keyword.get(opts, :tone_colors, true) == true
    }
  end

  defp normalize_syllables(%{syllables: list}) when is_list(list),
    do: Enum.filter(list, &is_map/1)

  defp normalize_syllables(list) when is_list(list), do: Enum.filter(list, &is_map/1)
  defp normalize_syllables(_), do: []

  defp normalize_raw_spans(syllables) do
    Enum.map(syllables, fn syllable ->
      {number(fetch(syllable, :start_ms)), number(fetch(syllable, :end_ms))}
    end)
  end

  defp spans_valid?([]), do: false

  defp spans_valid?(raw_spans) do
    Enum.all?(raw_spans, fn {start_ms, end_ms} ->
      is_number(start_ms) and is_number(end_ms) and start_ms >= 0 and end_ms > start_ms
    end)
  end

  defp resolve_duration(attempt, syllables, raw_spans, spans_valid?) do
    attempt_duration = positive_number(fetch(attempt, :duration_ms))

    max_end =
      raw_spans
      |> Enum.map(fn {_start, end_ms} -> if is_number(end_ms), do: end_ms, else: 0 end)
      |> Enum.max(fn -> 0 end)

    cond do
      is_number(attempt_duration) and attempt_duration > 0 ->
        duration = round(attempt_duration)
        if spans_valid? and max_end > duration, do: ceil(max_end), else: duration

      spans_valid? and max_end > 0 ->
        ceil(max_end)

      syllables == [] ->
        0

      true ->
        max(length(syllables) * 800, 1000)
    end
  end

  defp build_spans([], _raw_spans, _spans_valid?, _duration_ms), do: []

  defp build_spans(syllables, raw_spans, true, _duration_ms) do
    syllables
    |> Enum.zip(raw_spans)
    |> Enum.with_index()
    |> Enum.map(fn {{syllable, {start_ms, end_ms}}, position} ->
      span_map(syllable, position, round(start_ms), round(end_ms), false)
    end)
  end

  defp build_spans(syllables, _raw_spans, false, duration_ms) do
    count = length(syllables)
    segment = duration_ms / count

    syllables
    |> Enum.with_index()
    |> Enum.map(fn {syllable, position} ->
      start_ms = round(segment * position)

      end_ms =
        if position == count - 1 do
          duration_ms
        else
          round(segment * (position + 1))
        end

      span_map(syllable, position, start_ms, end_ms, true)
    end)
  end

  defp span_map(syllable, position, start_ms, end_ms, approximate?) do
    citation =
      tone_number(fetch(syllable, :citation_tone)) || tone_number(fetch(syllable, :expected_tone)) ||
        5

    surface = tone_number(fetch(syllable, :surface_tone)) || citation
    expected = tone_number(fetch(syllable, :expected_tone)) || citation

    accept_set =
      case fetch(syllable, :accept_set) do
        list when is_list(list) ->
          list |> Enum.map(&tone_number/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

        _ ->
          []
      end

    accept_set = Enum.uniq(accept_set ++ [surface, citation])

    %{
      index: integer_or(fetch(syllable, :index), position),
      hanzi: fetch(syllable, :hanzi) || "",
      citation_tone: citation,
      surface_tone: surface,
      expected_tone: expected,
      heard_tone: tone_number(fetch(syllable, :heard_tone)),
      policy_outcome:
        outcome_string(fetch(syllable, :policy_outcome) || fetch(syllable, :outcome)),
      start_ms: start_ms,
      end_ms: end_ms,
      accept_set: accept_set,
      approximate?: approximate?
    }
  end

  defp extract_reference(nil), do: nil
  defp extract_reference(%ReferenceContour{contour: contour}), do: contour
  defp extract_reference(%{"contour" => contour}), do: contour

  defp extract_reference(%{} = reference) do
    if Map.has_key?(reference, :contour), do: fetch(reference, :contour), else: reference
  end

  defp extract_reference(list) when is_list(list), do: list
  defp extract_reference(_), do: nil

  defp integer_or(value, _fallback) when is_integer(value), do: value
  defp integer_or(_, fallback), do: fallback

  defp outcome_string(nil), do: nil
  defp outcome_string(value) when is_atom(value), do: Atom.to_string(value)
  defp outcome_string(value) when is_binary(value), do: value
  defp outcome_string(_), do: nil

  defp positive_number(value) when is_number(value) and value > 0, do: value
  defp positive_number(_), do: nil

  defp number(value) when is_number(value), do: value

  defp number(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp number(_), do: nil

  defp tone_number(value) when value in 1..5, do: value
  defp tone_number(value) when is_float(value), do: tone_number(round(value))

  defp tone_number(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed in 1..5 -> parsed
      _ -> nil
    end
  end

  defp tone_number(_), do: nil

  defp fetch(map, key) when is_map(map) and is_atom(key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp fetch(map, key) when is_map(map) and is_binary(key), do: Map.get(map, key)
  defp fetch(_, _), do: nil
end
