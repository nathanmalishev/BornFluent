defmodule LanguageApp.Practice.Policy do
  @moduledoc """
  Pure grading policy: turns a normalized `Practice.Assessment` result plus
  `Practice.Sandhi` surface targets into fair per-syllable outcomes, feedback
  copy, sandhi notes and a summary.

  ## Outcomes

    * `:exact` - vendor `no_correction`, heard matches expected, no sandhi shift.
    * `:accepted_variant` - heard tone is in the syllable accept set (including
      sandhi realizations and TonePerfect `uncertain`/`review` overrides for
      accepted variants such as 一). Never rendered red.
    * `:unclear` - not enough signal or vendor mismatch we cannot call wrong
      (null heard/expected, vendor `no_correction` with heard outside accept
      set, `uncertain` with heard outside accept set). Never rendered red.
    * `:wrong` - vendor `review` and heard tone outside the accept set.
    * `:unassessable` - result is `assessable?: false` (never shown as 0).

  ## Return shape

      %{
        syllables: [syllable_result],
        notes: [String.t()],
        sandhi_notes: [String.t()],
        summary: %{
          assessable?: boolean(),
          reason: String.t() | nil,
          provider: ..., model_version: ..., engine_route: ..., test?: ...,
          scores: %{overall: ..., pronunciation: ..., ...},
          dimensions: %{tone: %{score: ..., decision: ..., color_class: ...}, ...},
          outcome_counts: %{exact: n, accepted_variant: n, unclear: n, wrong: n, unassessable: n},
          worst_dimension: atom() | nil,
          worst_tip: String.t() | nil,
          overall_outcome: atom()
        }
      }

  Decision bands follow TonePerfect: `>= 80` `"no_correction"` (green),
  `65..79` `"uncertain"` (amber), `< 65` `"review"` (red-ish). `color_class/1`
  maps policy outcomes/decisions to `"green" | "amber" | "red" | "slate"`;
  `accepted_variant` and `unclear` are never `"red"`.
  """

  alias LanguageApp.Practice.Pinyin

  @score_keys [:overall, :pronunciation, :initial, :final, :tone, :fluency, :integrity]
  @dimension_keys [:pronunciation, :initial, :final, :tone, :fluency]
  @outcome_keys [:exact, :accepted_variant, :unclear, :wrong, :unassessable]

  @type outcome :: :exact | :accepted_variant | :unclear | :wrong | :unassessable

  @doc """
  Evaluates a normalized assessment result against surface syllables.

  `surface_syllables` accepts either a list of `Practice.Sandhi` syllables or
  the full `%{syllables: [...], notes: ...}` map returned by `Sandhi.surface/3`.
  Returns `%{syllables: ..., notes: ..., sandhi_notes: ..., summary: ...}`.
  """
  @spec evaluate(map(), list() | map() | nil, keyword()) :: map()
  def evaluate(result, surface_syllables, opts \\ []) when is_map(result) or is_nil(result) do
    result = result || %{}
    result_syllables = result_syllables(result)
    surface_list = normalize_surface_input(surface_syllables)
    assessable? = assessable?(result)
    reason = get(result, :reason)

    effective_surface =
      if surface_list == [] and result_syllables != [] do
        Enum.map(result_syllables, &synthesize_surface_from_result(&1, &1))
      else
        surface_list
      end

    surface_by_index =
      effective_surface
      |> Enum.with_index()
      |> Map.new(fn {surface, position} ->
        {surface_index(surface) || position, surface}
      end)

    evaluated =
      cond do
        result_syllables != [] ->
          result_syllables
          |> Enum.with_index()
          |> Enum.map(fn {result_syllable, position} ->
            index = result_index(result_syllable) || position

            surface =
              Map.get(surface_by_index, index) ||
                synthesize_surface_from_result(result_syllable, result_syllable)

            evaluate_syllable(result_syllable, surface, index, assessable?, reason, opts)
          end)

        effective_surface != [] ->
          effective_surface
          |> Enum.sort_by(&(surface_index(&1) || 0))
          |> Enum.map(fn surface ->
            index = surface_index(surface) || 0
            placeholder = placeholder_result_syllable(surface, index)
            evaluate_syllable(placeholder, surface, index, assessable?, reason, opts)
          end)

        true ->
          []
      end

    notes = if assessable?, do: build_notes(evaluated), else: []

    summary =
      build_summary(result, evaluated, assessable?, reason)

    %{
      syllables: evaluated,
      notes: notes,
      sandhi_notes: notes,
      summary: summary
    }
  end

  @doc """
  Maps a numeric score to a TonePerfect decision band string.

  `>= 80` → `"no_correction"`, `65..79` → `"uncertain"`, `< 65` → `"review"`,
  `nil`/non-numeric → `nil`.
  """
  @spec decision_for_score(number() | nil) :: String.t() | nil
  def decision_for_score(score) when is_number(score) do
    cond do
      score >= 80 -> "no_correction"
      score >= 65 -> "uncertain"
      true -> "review"
    end
  end

  def decision_for_score(_), do: nil

  @doc """
  Colour class for a decision band or policy outcome.

  Never returns `"red"` for `:accepted_variant`, `:unclear` or `:unassessable`.
  """
  @spec color_class(atom() | String.t() | nil) :: String.t()
  def color_class(value) do
    cond do
      value in [
        "no_correction",
        :no_correction,
        :exact,
        "exact",
        :accepted_variant,
        "accepted_variant"
      ] ->
        "green"

      value in ["uncertain", :uncertain, :unclear, "unclear"] ->
        "amber"

      value in ["review", :review, :wrong, "wrong"] ->
        "red"

      true ->
        "slate"
    end
  end

  @doc "Colour class directly from a numeric score band."
  @spec color_class_for_score(number() | nil) :: String.t()
  def color_class_for_score(score), do: color_class(decision_for_score(score))

  @doc "Alias for `color_class/1` for callers naming decision colours explicitly."
  @spec decision_color_class(atom() | String.t() | nil) :: String.t()
  def decision_color_class(decision), do: color_class(decision)

  @doc "Friendly learner-facing copy for an unassessable reason."
  @spec unassessable_copy(String.t() | atom() | nil) :: String.t()
  def unassessable_copy(reason) do
    case reason_key(reason) do
      "no_speech" ->
        "We didn't hear anything — check your mic and try again."

      "no_audio" ->
        "We didn't hear anything — check your mic and try again."

      "too_short" ->
        "That was too short — say the whole phrase and try again."

      "too_long" ->
        "That was a little long — keep it concise and try again."

      "different_content" ->
        "That sounded like different text — listen once more and try again."

      "incomplete_reading" ->
        "Try reading the whole text before stopping."

      "content_mismatch_suspected" ->
        "Make sure you're reading the text shown, then try again."

      "unsupported_phonetic_symbols" ->
        "Some sounds in this recording couldn't be scored — try speaking clearly and record again."

      _ ->
        "We couldn't assess that recording — please try again."
    end
  end

  ## Per-syllable evaluation

  defp evaluate_syllable(result_syllable, surface, index, assessable?, reason, _opts) do
    tone = map_or_empty(get(result_syllable, :tone))
    initial = map_or_empty(get(result_syllable, :initial))
    final = map_or_empty(get(result_syllable, :final))

    raw_expected = tone_number(get(tone, :expected))
    heard = tone_number(get(tone, :heard))

    surface_citation =
      tone_number(get(surface, :citation_tone)) || raw_expected ||
        tone_from_pinyin(result_syllable)

    surface_tone =
      tone_number(get(surface, :surface_tone)) || surface_citation || raw_expected

    expected = raw_expected || surface_citation
    citation = surface_citation || expected
    accept_set = normalize_accept_set(get(surface, :accept_set), surface_tone, citation)
    rule = get(surface, :rule_fired)

    raw_decision = get(tone, :decision) || get(result_syllable, :decision)
    tone_score = get(tone, :score) || get(result_syllable, :score)
    decision = normalize_decision(raw_decision) || decision_atom_for_score(tone_score)

    hanzi =
      get(result_syllable, :hanzi) || get(surface, :hanzi) || ""

    pinyin = get(result_syllable, :pinyin)
    citation_pinyin = pinyin_with_tone(pinyin, citation)
    surface_pinyin = pinyin_with_tone(pinyin, surface_tone)

    {outcome, overridden?} =
      classify_outcome(assessable?, heard, expected, surface_tone, citation, accept_set, decision)

    style_note = style_note(outcome, heard, expected, surface_tone, citation, accept_set)
    coach_hint = coach_hint(outcome, hanzi, rule, citation, surface_tone, heard)

    feedback =
      build_feedback(outcome, %{
        citation_tone: citation,
        surface_tone: surface_tone,
        heard_tone: heard,
        accept_set: accept_set,
        rule_fired: rule,
        style_note: style_note,
        reason: reason
      })

    %{
      index: index,
      hanzi: hanzi,
      pinyin: pinyin,
      sandhi_group: get(surface, :sandhi_group),
      citation_pinyin: citation_pinyin,
      surface_pinyin: surface_pinyin,
      surface_tone: surface_tone,
      citation_tone: citation,
      expected_tone: expected,
      heard_tone: heard,
      accept_set: accept_set,
      accept_labels: get(surface, :accept_labels) || [],
      rule_fired: rule,
      outcome: outcome,
      policy_outcome: Atom.to_string(outcome),
      color_class: color_class(outcome),
      vendor_decision: decision_to_string(normalize_decision(raw_decision)),
      tone_decision: decision_to_string(decision),
      overridden?: overridden?,
      tone_score: tone_score,
      tone_confidence: get(tone, :confidence),
      alternatives: get(tone, :alternatives) || [],
      label: feedback.label,
      copy: feedback.copy,
      copy_zh: feedback.copy_zh,
      style_note: style_note,
      coach_hint: coach_hint,
      initial: initial,
      final: final,
      tone: tone,
      score: get(result_syllable, :score),
      start_ms: get(result_syllable, :start_ms),
      end_ms: get(result_syllable, :end_ms)
    }
  end

  defp classify_outcome(false, _heard, _expected, _surface, _citation, _accept, _decision),
    do: {:unassessable, false}

  defp classify_outcome(true, heard, expected, surface, _citation, accept, decision) do
    cond do
      is_nil(heard) ->
        {:unclear, false}

      is_nil(expected) and is_nil(surface) ->
        {:unclear, false}

      heard in accept ->
        cond do
          decision in [:uncertain, :review] ->
            {:accepted_variant, true}

          decision in [:no_correction, nil] ->
            if heard == expected and heard == surface do
              {:exact, false}
            else
              {:accepted_variant, false}
            end

          true ->
            {:accepted_variant, false}
        end

      true ->
        case decision do
          :review -> {:wrong, false}
          :uncertain -> {:unclear, false}
          :no_correction -> {:unclear, false}
          _ -> {:unclear, false}
        end
    end
  end

  defp style_note(:accepted_variant, heard, _expected, surface, citation, _accept) do
    if heard == citation and surface != citation do
      "Citation tone used — the sandhi target here is tone #{surface}."
    end
  end

  defp style_note(_, _, _, _, _, _), do: nil

  defp coach_hint(outcome, hanzi, rule, citation, _surface, heard)
       when outcome in [:wrong, :unclear] do
    cond do
      hanzi == "一" and rule in ["yi_ordinal", "yi_number", "yi_final"] and heard in [2, 4] ->
        "Here 一 keeps its citation tone yī — don't shift it."

      hanzi == "一" and rule in ["yi_before_t4", "yi_before_non_t4"] and heard == citation ->
        "This 一 changes before the next syllable — check the sandhi target."

      hanzi == "不" and is_nil(rule) and heard == 2 ->
        "不 stays bù before non-4th tones — no sandhi here."

      true ->
        nil
    end
  end

  defp coach_hint(_, _, _, _, _, _), do: nil

  defp build_feedback(outcome, ctx) do
    case outcome do
      :exact ->
        %{label: "Correct", copy: "Correct tone #{ctx.surface_tone}.", copy_zh: "声调正确"}

      :accepted_variant ->
        accepted_feedback(ctx)

      :unclear ->
        %{
          label: "Unclear",
          copy: "Not clear enough to judge — listen and try again.",
          copy_zh: "听不太清，再试一次"
        }

      :wrong ->
        expected_text =
          if ctx.surface_tone != ctx.citation_tone do
            "Expected tone #{ctx.surface_tone} (sandhi from #{ctx.citation_tone})"
          else
            "Expected tone #{ctx.surface_tone}"
          end

        heard_text =
          if is_integer(ctx.heard_tone), do: "heard tone #{ctx.heard_tone}", else: "tone unclear"

        copy_zh =
          if is_integer(ctx.heard_tone) do
            "期望第#{ctx.surface_tone}声，听到第#{ctx.heard_tone}声"
          else
            "期望第#{ctx.surface_tone}声，没听清"
          end

        %{
          label: "Try again",
          copy: "#{expected_text}, #{heard_text}.",
          copy_zh: copy_zh
        }

      :unassessable ->
        %{
          label: "Not assessable",
          copy: unassessable_copy(ctx.reason),
          copy_zh: "无法评估，请再试一次"
        }
    end
  end

  defp accepted_feedback(ctx) do
    copy =
      cond do
        not is_nil(ctx.style_note) ->
          "Accepted, with a soft style note: #{ctx.style_note}"

        true ->
          accepted_rule_copy(ctx)
      end

    %{
      label: "Accepted",
      copy: copy,
      copy_zh: accepted_copy_zh(ctx.rule_fired)
    }
  end

  defp accepted_rule_copy(%{rule_fired: rule} = ctx) do
    case rule do
      rule when rule in ["t3_t3", "t3_chain"] ->
        "Third-tone sandhi accepted: tone #{ctx.citation_tone} → #{ctx.surface_tone}."

      "bu_before_t4" ->
        "不 sandhi accepted: bù → bú before a 4th tone."

      "bu_reduplication_optional" ->
        "不 in A-not-A accepted (neutral or bú)."

      "yi_before_t4" ->
        "一 sandhi accepted: yī → yí before a 4th tone."

      "yi_before_non_t4" ->
        "一 sandhi accepted: yī → yì before a non-4th tone."

      "yi_reduplication_optional" ->
        "一 optional neutral accepted in reduplication."

      "optional_neutral" ->
        "Optional neutral tone accepted."

      "t2_raising" ->
        "Tone 2 raised like tone 1 here — accepted."

      "t4_lowering" ->
        "Tone 4 lowered/flattened here — accepted."

      _ ->
        "Accepted variant (heard tone #{ctx.heard_tone}; accepted tones: #{Enum.join(ctx.accept_set, ", ")})."
    end
  end

  defp accepted_copy_zh(rule) when rule in ["t3_t3", "t3_chain"], do: "第三声变调正确"

  defp accepted_copy_zh(rule) when rule in ["bu_before_t4", "bu_reduplication_optional"],
    do: "“不”变调正确"

  defp accepted_copy_zh(rule)
       when rule in ["yi_before_t4", "yi_before_non_t4", "yi_ordinal", "yi_number", "yi_final"],
       do: "“一”变调正确"

  defp accepted_copy_zh("optional_neutral"), do: "轻声可选，正确"
  defp accepted_copy_zh("t2_raising"), do: "第二声上扬，正确"
  defp accepted_copy_zh("t4_lowering"), do: "第四声降调，正确"
  defp accepted_copy_zh(_), do: "可接受的变体"

  ## Notes

  defp build_notes(syllables) do
    ordered = Enum.sort_by(syllables, & &1.index)
    t3_groups = t3_groups(ordered)
    t3_indexes = t3_groups |> List.flatten() |> Enum.map(& &1.index) |> MapSet.new()

    t3_notes =
      Enum.map(t3_groups, fn group ->
        first_index = group |> hd() |> Map.fetch!(:index)
        {first_index, third_tone_note(group)}
      end)

    other_notes =
      ordered
      |> Enum.reject(&MapSet.member?(t3_indexes, &1.index))
      |> Enum.flat_map(fn syllable ->
        case note_for_rule(syllable, ordered) do
          nil -> []
          note -> [{syllable.index, note}]
        end
      end)

    (t3_notes ++ other_notes)
    |> Enum.sort_by(fn {index, _note} -> index end)
    |> Enum.map(fn {_index, note} -> note end)
    |> Enum.uniq()
  end

  defp t3_groups(syllables) do
    if Enum.any?(syllables, &Map.has_key?(&1, :sandhi_group)) do
      syllables
      |> Enum.chunk_by(&Map.get(&1, :sandhi_group))
      |> Enum.filter(fn chunk ->
        group = Map.get(hd(chunk), :sandhi_group)
        not is_nil(group) and length(chunk) >= 2
      end)
    else
      # Fallback for caller-supplied maps without Sandhi's `sandhi_group` hint.
      syllables
      |> Enum.chunk_by(&(&1.citation_tone == 3))
      |> Enum.filter(fn chunk ->
        hd(chunk).citation_tone == 3 and
          length(chunk) >= 2 and
          Enum.any?(chunk, fn syllable ->
            syllable.rule_fired in ["t3_t3", "t3_chain"] or
              syllable.surface_tone != syllable.citation_tone
          end)
      end)
    end
  end

  defp third_tone_note(group) do
    hanzi_text = Enum.map_join(group, & &1.hanzi)
    citations = Enum.map_join(group, "-", & &1.citation_tone)
    surfaces = Enum.map_join(group, "-", & &1.surface_tone)

    if Enum.all?(group, &present_pinyin?/1) do
      citation_phrase = pinyin_phrase(group, :citation_tone)
      surface_phrase = pinyin_phrase(group, :surface_tone)
      "Third-tone sandhi: #{citation_phrase} → #{surface_phrase}"
    else
      "Third-tone sandhi: #{hanzi_text} (#{citations} → #{surfaces})"
    end
  end

  defp note_for_rule(syllable, ordered) do
    rule = syllable.rule_fired
    index = syllable.index

    case rule do
      "bu_before_t4" ->
        group = group_entries(ordered, index..(index + 1)//1)

        render_phrase_note(
          "不 sandhi",
          group,
          "#{syllable.hanzi} (#{syllable.citation_tone} → #{syllable.surface_tone})"
        )

      "bu_reduplication_optional" ->
        group = group_entries(ordered, (index - 1)..(index + 1)//1)
        phrase = phrase_or_hanzi(group, :citation_tone)
        "不 in A-not-A: #{phrase} (neutral or bú accepted)"

      rule when rule in ["yi_before_t4", "yi_before_non_t4"] ->
        group = group_entries(ordered, index..(index + 1)//1)
        render_phrase_note("一 sandhi", group, "#{syllable.hanzi} sandhi")

      rule when rule in ["yi_ordinal", "yi_number", "yi_final"] ->
        group =
          if index > 0 and rule in ["yi_ordinal", "yi_number"] do
            group_entries(ordered, (index - 1)..index//1)
          else
            [syllable]
          end

        phrase = phrase_or_hanzi(group, :citation_tone)
        "一 keeps citation yī: #{phrase}"

      "yi_reduplication_optional" ->
        group = group_entries(ordered, (index - 1)..(index + 1)//1)
        citation_phrase = phrase_or_hanzi(group, :citation_tone)
        surface_phrase = phrase_or_hanzi(group, :surface_tone)
        "一 optional neutral: #{citation_phrase} → #{surface_phrase}"

      "optional_neutral" ->
        citation = display_with_tone(syllable, syllable.citation_tone)
        neutral = display_with_tone(syllable, 5)
        "Optional neutral tone: #{citation} (or #{neutral})"

      "t2_raising" ->
        "Tone 2 may sound like tone 1 here: #{display_with_tone(syllable, syllable.surface_tone)}"

      "t4_lowering" ->
        "Tone 4 may flatten here: #{display_with_tone(syllable, syllable.surface_tone)}"

      _ ->
        nil
    end
  end

  defp render_phrase_note(title, group, fallback_text) do
    if Enum.all?(group, &present_pinyin?/1) do
      citation_phrase = pinyin_phrase(group, :citation_tone)
      surface_phrase = pinyin_phrase(group, :surface_tone)
      "#{title}: #{citation_phrase} → #{surface_phrase}"
    else
      "#{title}: #{fallback_text}"
    end
  end

  defp group_entries(ordered, range) do
    wanted = MapSet.new(range)

    ordered
    |> Enum.filter(&MapSet.member?(wanted, &1.index))
    |> Enum.sort_by(& &1.index)
  end

  defp phrase_or_hanzi([], _tone_field), do: ""

  defp phrase_or_hanzi(group, tone_field) do
    if Enum.all?(group, &present_pinyin?/1) do
      pinyin_phrase(group, tone_field)
    else
      Enum.map_join(group, & &1.hanzi)
    end
  end

  defp pinyin_phrase(entries, tone_field) do
    entries
    |> Enum.map(fn entry -> display_with_tone(entry, Map.get(entry, tone_field)) end)
    |> Enum.join(" ")
  end

  defp present_pinyin?(entry) do
    is_binary(entry.pinyin) and String.trim(entry.pinyin) != ""
  end

  defp pinyin_with_tone(pinyin, tone) do
    if is_binary(pinyin) and String.trim(pinyin) != "" and tone in 1..5 do
      try do
        Pinyin.apply_tone(pinyin, tone)
      rescue
        _ -> pinyin
      end
    end
  end

  defp display_with_tone(entry, tone) do
    if present_pinyin?(entry) and tone in 1..5 do
      try do
        Pinyin.apply_tone(entry.pinyin, tone)
      rescue
        _ -> entry.pinyin
      end
    else
      entry.hanzi
    end
  end

  ## Summary

  defp build_summary(result, syllables, assessable?, reason) do
    scores = normalized_scores(result)
    dimensions = build_dimensions(scores)
    {worst_dimension, worst_tip} = worst_dimension_tip(scores)

    counts =
      Map.merge(
        Map.new(@outcome_keys, &{&1, 0}),
        Enum.frequencies_by(syllables, & &1.outcome)
      )

    %{
      assessable?: assessable?,
      reason: reason,
      provider: get(result, :provider),
      model_version: get(result, :model_version),
      engine_route: get(result, :engine_route),
      test?: get(result, :test?),
      scores: scores,
      dimensions: dimensions,
      outcome_counts: counts,
      worst_dimension: worst_dimension,
      worst_tip: worst_tip,
      overall_outcome: overall_outcome(assessable?, counts)
    }
  end

  defp normalized_scores(result) do
    scores = map_or_empty(get(result, :scores))

    Map.new(@score_keys, fn key ->
      value = get(scores, key)
      {key, if(is_number(value), do: value, else: nil)}
    end)
  end

  defp build_dimensions(scores) do
    Map.new(@score_keys, fn key ->
      score = Map.get(scores, key)
      decision = decision_for_score(score)
      {key, %{score: score, decision: decision, color_class: color_class(decision)}}
    end)
  end

  defp worst_dimension_tip(scores) do
    candidates =
      for key <- @dimension_keys,
          score = Map.get(scores, key),
          is_number(score) do
        {key, score}
      end

    case Enum.min_by(candidates, fn {_key, score} -> score end, fn -> nil end) do
      nil ->
        {nil, nil}

      {key, _score} ->
        {key, worst_tip(key)}
    end
  end

  defp worst_tip(:tone),
    do: "Focus on the tone shape — listen once more, then try mirroring the contour."

  defp worst_tip(:initial),
    do: "Watch the initial consonant — make the first sound crisp, then finish the syllable."

  defp worst_tip(:final),
    do: "Watch the final vowel or nasal — hold each syllable to its full ending."

  defp worst_tip(:pronunciation),
    do: "Slow down slightly and say each syllable clearly, then try the whole phrase again."

  defp worst_tip(:fluency),
    do: "Try keeping a steady rhythm so the phrase flows without long pauses."

  defp worst_tip(_), do: "Listen to the model once more and try again."

  defp overall_outcome(false, _counts), do: :unassessable

  defp overall_outcome(true, counts) do
    cond do
      counts.wrong > 0 -> :wrong
      counts.unclear > 0 -> :unclear
      counts.accepted_variant > 0 -> :accepted_variant
      counts.exact > 0 -> :exact
      true -> :unclear
    end
  end

  ## Input normalization helpers

  defp result_syllables(result) do
    case get(result, :syllables) do
      list when is_list(list) -> Enum.filter(list, &is_map/1)
      _ -> []
    end
  end

  defp normalize_surface_input(%{syllables: list}) when is_list(list), do: list
  defp normalize_surface_input(list) when is_list(list), do: list
  defp normalize_surface_input(_), do: []

  defp synthesize_surface_from_result(result_syllable, _fallback) do
    tone = map_or_empty(get(result_syllable, :tone))
    expected = tone_number(get(tone, :expected)) || tone_from_pinyin(result_syllable) || 5

    %{
      index: result_index(result_syllable) || 0,
      hanzi: get(result_syllable, :hanzi) || "",
      citation_tone: expected,
      surface_tone: expected,
      accept_set: [expected],
      accept_labels: [],
      rule_fired: nil
    }
  end

  defp placeholder_result_syllable(surface, index) do
    citation = tone_number(get(surface, :citation_tone)) || 5
    component = empty_component()

    %{
      index: index,
      hanzi: get(surface, :hanzi) || "",
      pinyin: nil,
      score: nil,
      decision: nil,
      start_ms: nil,
      end_ms: nil,
      initial: component,
      final: component,
      tone: Map.put(component, :expected, citation)
    }
  end

  defp empty_component do
    %{
      expected: nil,
      heard: nil,
      score: nil,
      decision: nil,
      confidence: nil,
      alternatives: [],
      reason: nil,
      flagged: false,
      agrees_with_prompt: nil,
      advice: nil
    }
  end

  defp surface_index(surface), do: get(surface, :index)
  defp result_index(syllable), do: get(syllable, :index)

  defp assessable?(result) do
    case get(result, :assessable?) do
      false -> false
      _ -> true
    end
  end

  defp tone_from_pinyin(result_syllable) do
    case get(result_syllable, :pinyin) do
      pinyin when is_binary(pinyin) and pinyin != "" ->
        try do
          Pinyin.tone_of(pinyin)
        rescue
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp tone_number(nil), do: nil
  defp tone_number(tone) when tone in 1..5, do: tone
  defp tone_number(tone) when is_float(tone), do: tone_number(round(tone))

  defp tone_number(tone) when is_binary(tone) do
    case Integer.parse(String.trim(tone)) do
      {value, ""} when value in 1..5 -> value
      _ -> nil
    end
  end

  defp tone_number(_), do: nil

  defp normalize_accept_set(accept_set, surface_tone, citation) do
    from_surface =
      case accept_set do
        list when is_list(list) ->
          list
          |> Enum.map(&tone_number/1)
          |> Enum.reject(&is_nil/1)

        _ ->
          []
      end

    defaults = [surface_tone, citation] |> Enum.filter(&(&1 in 1..5))

    Enum.uniq(from_surface ++ defaults)
    |> ensure_surface_first(surface_tone)
  end

  defp ensure_surface_first(list, surface_tone) do
    if surface_tone in list do
      [surface_tone | List.delete(list, surface_tone)]
    else
      list
    end
  end

  defp normalize_decision(nil), do: nil
  defp normalize_decision(:no_correction), do: :no_correction
  defp normalize_decision(:uncertain), do: :uncertain
  defp normalize_decision(:review), do: :review
  defp normalize_decision("no_correction"), do: :no_correction
  defp normalize_decision("uncertain"), do: :uncertain
  defp normalize_decision("review"), do: :review
  defp normalize_decision(_), do: nil

  defp decision_atom_for_score(score) when is_number(score) do
    score |> decision_for_score() |> normalize_decision()
  end

  defp decision_atom_for_score(_), do: nil

  defp decision_to_string(nil), do: nil
  defp decision_to_string(decision) when is_atom(decision), do: Atom.to_string(decision)
  defp decision_to_string(decision) when is_binary(decision), do: decision

  defp reason_key(nil), do: nil
  defp reason_key(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_key(reason) when is_binary(reason), do: reason
  defp reason_key(_), do: nil

  defp get(map, key) when is_map(map) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp get(_, _), do: nil

  defp map_or_empty(%{} = map), do: map
  defp map_or_empty(_), do: %{}
end
