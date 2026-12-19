defmodule LanguageApp.Practice.ToneTargets do
  @moduledoc """
  Canonical tone target bands/lines for pitch-chart rendering.

  `build/1` takes syllable spans (`index`, `start_ms`, `end_ms`,
  `surface_tone`, `citation_tone`, `accept_set`) and returns:

      %{
        expected: %{syllable_index => %{line: [[t_frac, semitone]], band: [[t_frac, lo, hi]]}},
        y_range: [-8.0, 8.0]
      }

  `t_frac` is normalized 0..1 within each syllable span and semitones are
  relative to the speaker's median pitch (Chao-style, deliberately tolerant, not
  exact thresholds). Shapes are chosen from `surface_tone` (so third-tone
  sandhi uses the relaxed T2 target), with special handling for:

    * T1 high level
    * T2 rising (allows an initial dip); sandhi-T2 (`surface 2`, `citation 3`)
      is a lower/shorter relaxed rise
    * T3 low: non-final syllables are low-flat half-third; phrase-final T3 has
      a low dip with an optional-rise band at the end
    * T4 falling
    * T5 neutral short mid/low

  When `accept_set` contains other tone categories (e.g. `[2, 3]` for sandhi or
  `[4, 5]` for optional neutral), the `band` is widened to cover those accepted
  contours while `line` remains the surface target.
  """

  @y_range [-8.0, 8.0]

  @shapes %{
    1 => %{line: [[0.0, 4.0], [0.5, 4.2], [1.0, 4.0]], tolerances: [0.9, 0.9, 0.9]},
    2 => %{
      line: [[0.0, -1.0], [0.2, -1.4], [0.65, 1.2], [1.0, 3.8]],
      tolerances: [1.1, 1.1, 1.1, 1.1]
    },
    3 => %{line: [[0.0, -3.4], [0.5, -4.2], [1.0, -3.8]], tolerances: [1.0, 1.0, 1.0]},
    4 => %{
      line: [[0.0, 4.2], [0.35, 2.4], [1.0, -3.6]],
      tolerances: [1.0, 1.0, 1.0]
    },
    5 => %{line: [[0.0, -0.8], [1.0, -1.6]], tolerances: [1.0, 1.0]}
  }

  @sandhi_t2 %{
    line: [[0.0, -0.8], [0.25, -1.0], [0.7, 0.8], [1.0, 2.6]],
    tolerances: [1.0, 1.0, 1.0, 1.0]
  }

  @final_t3 %{
    line: [[0.0, -2.2], [0.45, -4.8], [1.0, -2.4]],
    # Wider upper bound at the end allows the optional phrase-final rise.
    tolerances: [1.0, 1.0, 2.4]
  }

  @type syllable_target :: %{
          line: [[number()]],
          band: [[number()]]
        }

  @type result :: %{expected: %{integer() => syllable_target()}, y_range: [float()]}

  @doc "Builds expected target lines/bands keyed by syllable index."
  @spec build([map()] | nil) :: result()
  def build(nil), do: %{expected: %{}, y_range: @y_range}
  def build([]), do: %{expected: %{}, y_range: @y_range}

  def build(syllables) when is_list(syllables) do
    count = length(syllables)

    expected =
      syllables
      |> Enum.with_index()
      |> Map.new(fn {syllable, position} ->
        index = fetch(syllable, :index)
        index = if is_integer(index), do: index, else: position
        final? = position == count - 1
        {index, build_target(syllable, final?)}
      end)

    %{expected: expected, y_range: @y_range}
  end

  defp build_target(syllable, final?) do
    citation = tone_number(fetch(syllable, :citation_tone)) || 5
    surface = tone_number(fetch(syllable, :surface_tone)) || citation
    accept_set = normalize_accept_set(fetch(syllable, :accept_set), surface, citation)

    shape = shape_for(surface, citation, final?)
    line = round_line(shape.line)
    fractions = Enum.map(line, fn [frac, _value] -> frac end)
    tolerances = shape.tolerances

    band =
      line
      |> Enum.with_index()
      |> Enum.map(fn {[frac, value], index} ->
        tolerance = Enum.at(tolerances, index, 1.0)
        [frac, round2(value - tolerance), round2(value + tolerance)]
      end)

    band =
      accept_set
      |> Enum.reject(&(&1 == surface))
      |> Enum.reduce(band, fn accepted_tone, acc ->
        alt_shape = shape_for(accepted_tone, accepted_tone, final?)
        alt_line = round_line(alt_shape.line)

        acc
        |> Enum.with_index()
        |> Enum.map(fn {[frac, lo, hi], index} ->
          alt_value = sample_line(alt_line, frac)
          tolerance = Enum.at(alt_shape.tolerances, index, 1.0)
          [frac, round2(min(lo, alt_value - tolerance)), round2(max(hi, alt_value + tolerance))]
        end)
      end)

    # Ensure fractions align with line fractions (accept_set widening preserves them).
    _ = fractions
    %{line: line, band: band}
  end

  defp shape_for(3, _citation, true), do: @final_t3
  defp shape_for(3, _citation, false), do: Map.fetch!(@shapes, 3)
  defp shape_for(2, 3, _final?), do: @sandhi_t2
  defp shape_for(tone, _citation, _final?), do: Map.get(@shapes, tone, Map.fetch!(@shapes, 5))

  defp round_line(line) do
    Enum.map(line, fn [frac, value] -> [round2(frac), round2(value)] end)
  end

  defp sample_line(line, frac) do
    case line do
      [[_f, value]] ->
        value

      [[f0, v0], [f1, v1] | rest] ->
        cond do
          frac <= f0 -> v0
          frac <= f1 -> v0 + (v1 - v0) * ((frac - f0) / max(f1 - f0, 1.0e-9))
          rest == [] -> v1
          true -> sample_line([[f1, v1] | rest], frac)
        end
    end
  end

  defp normalize_accept_set(list, surface, citation) when is_list(list) do
    tones =
      list
      |> Enum.map(&tone_number/1)
      |> Enum.reject(&is_nil/1)

    Enum.uniq(tones ++ [surface, citation])
  end

  defp normalize_accept_set(_, surface, citation), do: Enum.uniq([surface, citation])

  defp tone_number(value) when value in 1..5, do: value
  defp tone_number(value) when is_float(value), do: tone_number(round(value))

  defp tone_number(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} when parsed in 1..5 -> parsed
      _ -> nil
    end
  end

  defp tone_number(_), do: nil

  defp round2(value) when is_number(value), do: Float.round(value * 1.0, 2)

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
