defmodule LanguageApp.Practice.Sandhi do
  @moduledoc """
  Pure Mandarin tone-sandhi rules and per-syllable accept sets.

  `surface(hanzi_list, citation_tones, opts)` turns citation tones (1–5) into
  surface targets plus per-syllable accept sets:

      %{
        syllables: [
          %{index: 0, hanzi: "你", citation_tone: 3, surface_tone: 2,
            accept_set: [2, 3], accept_labels: [...], rule_fired: "t3_t3"},
          %{index: 1, hanzi: "好", citation_tone: 3, surface_tone: 3,
            accept_set: [3], accept_labels: [...], rule_fired: nil}
        ],
        notes: ["Third-tone sandhi: 你好 (3-3 → 2-3)"]
      }

  ## Rules (v1, tone-category only)

    * T3 + T3 → T2 + T3 within a segment; first syllable accepts `[2, 3]`
      (relaxed T2 or under-applied citation T3).
    * 3+ T3 chains use a left-to-right surface heuristic and accept both
      `2-2-3` / `3-2-3` groupings where ambiguous (`rule_fired: "t3_chain"`).
    * 不 before T4 → T2 (accept `[2, 4]`); elsewhere stays T4. A-not-A
      reduplication (`是不是`) optionally neutralises: surface T4, accept
      `[4, 2, 5]`.
    * 一: `yí` (T2) before T4; `yì` (T4) before T1/T2/T3; `yī` (T1) when
      final, ordinal (`第一`), or in number context (`十一`, `一一`, before a
      digit Hanzi); optional neutral in reduplication (`看一看`, surface T5,
      accept `[5, 1]`). Sandhi forms accept both surface and citation tone.
    * Optional neutral (`:optional_neutral` indexes) accepts neutral 5 in
      addition to the surface/citation tone.
    * T2 raising in `1-2-X` / `2-2-X` accepts T1-like (`accept_set` adds 1,
      `rule_fired: "t2_raising"`).
    * T4 lowering in `3-4-X` / `4-4-X` accepts mid-level tone 3 in addition to
      T4 (`rule_fired: "t4_lowering"`).
    * Half-third non-final T3 is accepted as the same tone category (T3
      low/full); sandhi-T2 accepts relaxed T2 (tone category 2).

  ## Options

    * `:segments` - word/phrase grouping as a list of `{start, end}` tuples,
      ranges, or lists of indexes (end-exclusive for tuples/ranges). Sandhi
      never crosses an explicit segment boundary. Defaults to one segment
      covering the whole list.
    * `:optional_neutral` - indexes that may be neutral or full tone.
    * `:variety` - `:putonghua` (default); `:taiwan` is accepted now with the
      same rules (variety-specific flags deferred).
    * `:context` - map/keyword overrides for 一: `:ordinal`, `:number`,
      `:final` (list of indexes; aliases `:ordinal_indexes`,
      `:number_indexes`, `:final_indexes`).
  """

  @tone3 3
  @tone5 5
  @digit_hanzi ~w(零 一 二 三 四 五 六 七 八 九 十 百 千 万 亿 两)

  @type syllable :: %{
          index: non_neg_integer(),
          hanzi: String.t(),
          citation_tone: 1..5,
          surface_tone: 1..5,
          accept_set: [1..5],
          accept_labels: [String.t()],
          rule_fired: String.t() | nil
        }

  @type result :: %{syllables: [syllable()], notes: [String.t()]}

  @doc """
  Splits a Hanzi text into phrase segments at punctuation/whitespace breaks.

  Returns a list of `{start_hanzi_index, end_hanzi_index_exclusive}` tuples
  suitable for the `:segments` option of `surface/3`. Only `\p{Han}`
  graphemes count toward indexes; punctuation/whitespace/digits end a segment.
  Returns `[]` when the text contains no Hanzi.
  """
  @spec phrase_segments(String.t()) :: [{non_neg_integer(), non_neg_integer()}]
  def phrase_segments(text) when is_binary(text) do
    text
    |> String.graphemes()
    |> Enum.reduce({[], nil, 0}, fn grapheme, {segments, start_index, next_index} ->
      if Regex.match?(~r/^\p{Han}$/u, grapheme) do
        start_index = if is_nil(start_index), do: next_index, else: start_index
        {segments, start_index, next_index + 1}
      else
        if is_nil(start_index) do
          {segments, nil, next_index}
        else
          {segments ++ [{start_index, next_index}], nil, next_index}
        end
      end
    end)
    |> case do
      {segments, nil, _next_index} ->
        segments

      {segments, start_index, next_index} ->
        segments ++ [{start_index, next_index}]
    end
  end

  def phrase_segments(_), do: []

  @doc """
  Computes surface tones, accept sets, rules and notes for a syllable list.
  """
  @spec surface([String.t()], [1..5], keyword()) :: result()
  def surface(hanzi_list, citation_tones, opts \\ [])
      when is_list(hanzi_list) and is_list(citation_tones) and is_list(opts) do
    if length(hanzi_list) != length(citation_tones) do
      raise ArgumentError,
            "hanzi_list and citation_tones must have the same length, got " <>
              "#{length(hanzi_list)} and #{length(citation_tones)}"
    end

    count = length(hanzi_list)

    if count == 0 do
      %{syllables: [], notes: []}
    else
      hanzi_tuple = List.to_tuple(hanzi_list)
      citation_tuple = citation_tones |> Enum.map(&normalize_tone/1) |> List.to_tuple()
      context = context_from_opts(Keyword.get(opts, :context))

      syllables =
        Map.new(0..(count - 1), fn index ->
          tone = elem(citation_tuple, index)

          {index,
           %{
             index: index,
             hanzi: elem(hanzi_tuple, index),
             citation_tone: tone,
             surface_tone: tone,
             accept_set: [tone],
             accept_labels: [],
             rule_fired: nil,
             sandhi_group: nil
           }}
        end)

      {syllables, notes} =
        apply_special_rules(syllables, hanzi_tuple, citation_tuple, count, context)

      {syllables, notes} =
        apply_t3_sandhi(syllables, hanzi_tuple, citation_tuple, count, opts, notes)

      {syllables, notes} =
        apply_optional_neutral(syllables, count, opts, notes)

      {syllables, notes} = apply_tonetic_rules(syllables, citation_tuple, count, notes)

      ordered =
        syllables
        |> Map.values()
        |> Enum.sort_by(& &1.index)
        |> Enum.map(fn syllable ->
          syllable
          |> Map.update!(:accept_set, &Enum.uniq/1)
          |> Map.put(:accept_labels, accept_labels(syllable))
        end)

      notes =
        notes
        |> Enum.sort_by(fn {index, _note} -> index end)
        |> Enum.map(fn {_index, note} -> note end)
        |> Enum.uniq()

      %{syllables: ordered, notes: notes}
    end
  end

  ## Special rules: 不, 一

  defp apply_special_rules(syllables, hanzi_tuple, citation_tuple, count, context) do
    Enum.reduce(0..(count - 1), {syllables, []}, fn index, {acc, notes} ->
      case elem(hanzi_tuple, index) do
        "不" -> apply_bu(acc, notes, index, hanzi_tuple, citation_tuple, count)
        "一" -> apply_yi(acc, notes, index, hanzi_tuple, citation_tuple, count, context)
        "儿" -> apply_erhua(acc, index, citation_tuple)
        _ -> {acc, notes}
      end
    end)
  end

  defp apply_erhua(syllables, index, citation_tuple) do
    tone = elem(citation_tuple, index)

    cond do
      tone == 2 ->
        {put_syllable(syllables, index, %{
           surface_tone: 2,
           accept_set: [2, 5],
           rule_fired: "erhua"
         }), []}

      tone == 5 ->
        {put_syllable(syllables, index, %{
           surface_tone: 5,
           accept_set: [5, 2],
           rule_fired: "erhua"
         }), []}

      true ->
        {syllables, []}
    end
  end

  defp apply_bu(syllables, notes, index, hanzi_tuple, citation_tuple, count) do
    hanzi = elem(hanzi_tuple, index)
    prev_hanzi = hanzi_at(hanzi_tuple, index - 1, count)
    next_hanzi = hanzi_at(hanzi_tuple, index + 1, count)
    next_tone = tone_at(citation_tuple, index + 1, count)

    cond do
      not is_nil(prev_hanzi) and prev_hanzi == next_hanzi ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 4,
            accept_set: [4, 2, 5],
            rule_fired: "bu_reduplication_optional"
          })

        note = "不 in A-not-A: #{prev_hanzi}不#{next_hanzi} (neutral or bú accepted)"
        {syllables, [{index, note} | notes]}

      next_tone == 4 ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 2,
            accept_set: [2, 4],
            rule_fired: "bu_before_t4"
          })

        note = "不 sandhi: #{hanzi}#{next_hanzi} (4-4 → 2-4)"
        {syllables, [{index, note} | notes]}

      true ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 4,
            accept_set: [4],
            rule_fired: nil
          })

        {syllables, notes}
    end
  end

  defp apply_yi(syllables, notes, index, hanzi_tuple, citation_tuple, count, context) do
    prev_hanzi = hanzi_at(hanzi_tuple, index - 1, count)
    next_hanzi = hanzi_at(hanzi_tuple, index + 1, count)
    next_tone = tone_at(citation_tuple, index + 1, count)

    ordinal? = index in context.ordinal or prev_hanzi == "第"
    number? = index in context.number or number_context?(prev_hanzi, next_hanzi)
    final? = index in context.final or index == count - 1
    redup? = not is_nil(prev_hanzi) and prev_hanzi == next_hanzi

    cond do
      ordinal? ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 1,
            accept_set: [1],
            rule_fired: "yi_ordinal"
          })

        note = "一 keeps citation yī: ordinal context (#{prev_hanzi}#{elem(hanzi_tuple, index)})"
        {syllables, [{index, note} | notes]}

      number? ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 1,
            accept_set: [1],
            rule_fired: "yi_number"
          })

        note = "一 keeps citation yī: number context"
        {syllables, [{index, note} | notes]}

      final? ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 1,
            accept_set: [1],
            rule_fired: "yi_final"
          })

        note = "一 keeps citation yī: final syllable"
        {syllables, [{index, note} | notes]}

      redup? ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 5,
            accept_set: [5, 1],
            rule_fired: "yi_reduplication_optional"
          })

        note = "一 optional neutral: #{prev_hanzi}一#{next_hanzi} (neutral or yī accepted)"
        {syllables, [{index, note} | notes]}

      next_tone == 4 ->
        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 2,
            accept_set: [2, 1],
            rule_fired: "yi_before_t4"
          })

        note = "一 sandhi: 一#{next_hanzi} (1-4 → 2-4)"
        {syllables, [{index, note} | notes]}

      true ->
        next_label = if is_nil(next_tone), do: 5, else: next_tone

        syllables =
          put_syllable(syllables, index, %{
            surface_tone: 4,
            accept_set: [4, 1],
            rule_fired: "yi_before_non_t4"
          })

        note = "一 sandhi: 一#{next_hanzi} (1-#{next_label} → 4-#{next_label})"
        {syllables, [{index, note} | notes]}
    end
  end

  defp number_context?(prev_hanzi, next_hanzi) do
    (not is_nil(prev_hanzi) and prev_hanzi in @digit_hanzi) or
      (not is_nil(next_hanzi) and next_hanzi in @digit_hanzi)
  end

  ## T3 sandhi

  defp apply_t3_sandhi(syllables, hanzi_tuple, citation_tuple, count, opts, notes) do
    segments = normalize_segments(Keyword.get(opts, :segments), count)

    Enum.reduce(segments, {syllables, notes}, fn segment_indexes, {syl_acc, note_acc} ->
      runs = t3_runs(segment_indexes, citation_tuple)

      Enum.reduce(runs, {syl_acc, note_acc}, fn run, {syl_acc, note_acc} ->
        if length(run) >= 2 do
          apply_t3_run(syl_acc, note_acc, run, hanzi_tuple, citation_tuple, count)
        else
          {syl_acc, note_acc}
        end
      end)
    end)
  end

  defp t3_runs(segment_indexes, citation_tuple) do
    sorted = Enum.sort(segment_indexes)

    {runs, current} =
      Enum.reduce(sorted, {[], []}, fn index, {runs, current} ->
        tone = safe_tone(citation_tuple, index)

        cond do
          tone != @tone3 ->
            {flush_run(runs, current), []}

          current == [] ->
            {runs, [index]}

          List.last(current) + 1 == index ->
            {runs, current ++ [index]}

          true ->
            {flush_run(runs, current), [index]}
        end
      end)

    runs
    |> flush_run(current)
    |> Enum.reverse()
  end

  defp flush_run(runs, []), do: runs
  defp flush_run(runs, run), do: [run | runs]

  defp apply_t3_run(syllables, notes, run, hanzi_tuple, _citation_tuple, _count) do
    run_length = length(run)

    citations = List.duplicate(@tone3, run_length)
    left = left_to_right(citations)
    right = right_to_left(citations)

    rule = if run_length == 2, do: "t3_t3", else: "t3_chain"

    syllables =
      run
      |> Enum.with_index()
      |> Enum.reduce(syllables, fn {index, position}, acc ->
        surface = Enum.at(left, position)
        alternate = Enum.at(right, position)
        citation = @tone3

        accept_extra =
          [alternate, citation]
          |> Enum.reject(&(&1 == surface))
          |> Enum.uniq()

        accept_set = Enum.uniq([surface | accept_extra])

        ruled =
          if surface != citation do
            rule
          else
            nil
          end

        put_syllable(acc, index, %{
          surface_tone: surface,
          accept_set: accept_set,
          rule_fired: ruled,
          sandhi_group: hd(run)
        })
      end)

    hanzi_text = run |> Enum.map(&elem(hanzi_tuple, &1)) |> Enum.join()
    citations_text = Enum.join(citations, "-")
    surfaces_text = Enum.join(left, "-")
    note = "Third-tone sandhi: #{hanzi_text} (#{citations_text} → #{surfaces_text})"

    {syllables, [{hd(run), note} | notes]}
  end

  defp left_to_right(tones) do
    last_index = length(tones) - 2

    Enum.reduce(0..last_index, tones, fn index, acc ->
      if Enum.at(acc, index) == @tone3 and Enum.at(acc, index + 1) == @tone3 do
        List.replace_at(acc, index, 2)
      else
        acc
      end
    end)
  end

  defp right_to_left(tones) do
    last_index = length(tones) - 2

    Enum.reduce(last_index..0//-1, tones, fn index, acc ->
      if Enum.at(acc, index) == @tone3 and Enum.at(acc, index + 1) == @tone3 do
        List.replace_at(acc, index, 2)
      else
        acc
      end
    end)
  end

  ## Optional neutral

  defp apply_optional_neutral(syllables, count, opts, notes) do
    indexes =
      opts
      |> Keyword.get(:optional_neutral, [])
      |> normalize_indexes(count)

    Enum.reduce(indexes, {syllables, notes}, fn index, {syl_acc, note_acc} ->
      syllable = Map.fetch!(syl_acc, index)

      if syllable.citation_tone == @tone5 do
        {syl_acc, note_acc}
      else
        accept_set = Enum.uniq(syllable.accept_set ++ [@tone5])
        rule_fired = syllable.rule_fired || "optional_neutral"

        updated =
          put_syllable(syl_acc, index, %{
            accept_set: accept_set,
            rule_fired: rule_fired
          })

        note =
          "Optional neutral tone: #{syllable.hanzi} (tone #{syllable.citation_tone} or neutral)"

        {updated, [{index, note} | note_acc]}
      end
    end)
  end

  ## T2 raising / T4 lowering

  defp apply_tonetic_rules(syllables, citation_tuple, count, notes) when count >= 3 do
    Enum.reduce(1..(count - 2), {syllables, notes}, fn index, {syl_acc, note_acc} ->
      syllable = Map.fetch!(syl_acc, index)
      citation = syllable.citation_tone
      prev_tone = safe_tone(citation_tuple, index - 1)
      next_tone = safe_tone(citation_tuple, index + 1)

      cond do
        citation == 2 and prev_tone in [1, 2] and next_tone in [1, 2, 3, 4] ->
          accept_set = Enum.uniq(syllable.accept_set ++ [1])
          rule_fired = syllable.rule_fired || "t2_raising"

          updated =
            put_syllable(syl_acc, index, %{
              accept_set: accept_set,
              rule_fired: rule_fired
            })

          {updated, note_acc}

        citation == 4 and syllable.rule_fired != "bu_reduplication_optional" and
          prev_tone in [3, 4] and next_tone in [1, 4] ->
          accept_set = Enum.uniq(syllable.accept_set ++ [3])
          rule_fired = syllable.rule_fired || "t4_lowering"

          updated =
            put_syllable(syl_acc, index, %{
              accept_set: accept_set,
              rule_fired: rule_fired
            })

          {updated, note_acc}

        true ->
          {syl_acc, note_acc}
      end
    end)
  end

  defp apply_tonetic_rules(syllables, _citation_tuple, _count, notes), do: {syllables, notes}

  ## Segments and context

  defp normalize_segments(nil, count) do
    if count == 0, do: [], else: [Enum.to_list(0..(count - 1))]
  end

  defp normalize_segments(segments, count) when is_list(segments) do
    groups =
      segments
      |> Enum.map(&normalize_segment(&1, count))
      |> Enum.reject(&(&1 == []))

    covered = groups |> List.flatten() |> MapSet.new()
    missing = Enum.reject(Enum.to_list(0..(count - 1)//1), &MapSet.member?(covered, &1))

    (groups ++ Enum.map(missing, &[&1]))
    |> Enum.uniq()
    |> Enum.sort_by(&List.first/1)
  end

  defp normalize_segments(_segments, count), do: normalize_segments(nil, count)

  defp normalize_segment({start_index, end_index}, count)
       when is_integer(start_index) and is_integer(end_index) do
    Enum.filter(start_index..(end_index - 1)//1, &valid_index?(&1, count))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp normalize_segment(%Range{} = range, count) do
    range
    |> Enum.filter(&valid_index?(&1, count))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp normalize_segment(indexes, count) when is_list(indexes) do
    indexes
    |> Enum.filter(&is_integer/1)
    |> Enum.filter(&valid_index?(&1, count))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp normalize_segment(_other, _count), do: []

  defp normalize_indexes(indexes, count) when is_list(indexes) do
    indexes
    |> Enum.filter(&is_integer/1)
    |> Enum.filter(&valid_index?(&1, count))
    |> Enum.uniq()
  end

  defp normalize_indexes(_other, _count), do: []

  defp valid_index?(index, count), do: index >= 0 and index < count

  defp context_from_opts(nil),
    do: %{ordinal: MapSet.new(), number: MapSet.new(), final: MapSet.new()}

  defp context_from_opts(context) when is_map(context) or is_list(context) do
    %{
      ordinal: context_indexes(context, [:ordinal, :ordinal_indexes]),
      number: context_indexes(context, [:number, :number_indexes]),
      final: context_indexes(context, [:final, :final_indexes])
    }
  end

  defp context_from_opts(_), do: context_from_opts(nil)

  defp context_indexes(context, keys) do
    values =
      Enum.flat_map(keys, fn key ->
        value =
          cond do
            is_map(context) and Map.has_key?(context, key) -> Map.get(context, key)
            is_list(context) and Keyword.keyword?(context) -> Keyword.get(context, key)
            true -> nil
          end

        case value do
          list when is_list(list) -> Enum.filter(list, &is_integer/1)
          index when is_integer(index) -> [index]
          _ -> []
        end
      end)

    MapSet.new(values)
  end

  ## Helpers

  defp put_syllable(syllables, index, updates) do
    Map.update!(syllables, index, &Map.merge(&1, updates))
  end

  defp hanzi_at(tuple, index, count) do
    if index >= 0 and index < count, do: elem(tuple, index), else: nil
  end

  defp tone_at(tuple, index, count) do
    if index >= 0 and index < count, do: elem(tuple, index), else: nil
  end

  defp safe_tone(tuple, index) do
    if index >= 0 and index < tuple_size(tuple), do: elem(tuple, index), else: nil
  end

  defp normalize_tone(nil), do: @tone5
  defp normalize_tone(tone) when tone in 1..5, do: tone
  defp normalize_tone(tone), do: raise(ArgumentError, "invalid tone: #{inspect(tone)}")

  defp accept_labels(syllable) do
    Enum.map(syllable.accept_set, fn tone ->
      cond do
        tone == syllable.surface_tone and tone != syllable.citation_tone ->
          "#{tone_name(tone)} · surface (#{syllable.rule_fired || "sandhi"})"

        tone == syllable.citation_tone and tone != syllable.surface_tone ->
          "#{tone_name(tone)} · citation"

        tone == @tone5 and syllable.citation_tone != @tone5 ->
          "neutral (optional)"

        true ->
          tone_name(tone)
      end
    end)
  end

  defp tone_name(tone) do
    case tone do
      1 -> "high level (T1)"
      2 -> "rising (T2)"
      3 -> "low/dipping (T3)"
      4 -> "falling (T4)"
      5 -> "neutral (T5)"
    end
  end
end
