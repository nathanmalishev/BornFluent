defmodule LanguageApp.Practice.PolicyTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Practice.{Policy, Sandhi}

  defp component do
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

  defp syllable(index, hanzi, expected, heard, decision, opts) do
    score = Keyword.get(opts, :score)

    %{
      index: index,
      hanzi: hanzi,
      pinyin: Keyword.get(opts, :pinyin),
      start_ms: Keyword.get(opts, :start_ms, 200 + index * 250),
      end_ms: Keyword.get(opts, :end_ms, 450 + index * 250),
      score: score,
      decision: decision,
      initial: component(),
      final: component(),
      tone: %{
        component()
        | expected: expected,
          heard: heard,
          score: score,
          decision: decision,
          confidence: "high"
      }
    }
  end

  defp result(syllables, opts \\ []) do
    Map.merge(
      %{
        provider: "toneperfect",
        request_id: "req-test",
        model_version: "test-model",
        engine_route: "primary",
        assessable?: true,
        reason: nil,
        warnings: [],
        duration_ms: 1000,
        credits: 1,
        latency_ms: 10,
        test?: true,
        raw: %{},
        scores: %{
          overall: 86,
          pronunciation: 90,
          initial: 91,
          final: 89,
          tone: 82,
          fluency: 90,
          integrity: 96
        },
        syllables: syllables
      },
      Map.new(opts)
    )
  end

  defp evaluate(syllables, hanzi, citation_tones, sandhi_opts \\ [], result_opts \\ []) do
    surface = Sandhi.surface(hanzi, citation_tones, sandhi_opts)
    Policy.evaluate(result(syllables, result_opts), surface)
  end

  describe "accepted sandhi variants never go red" do
    test "你好: heard 2 for 你 is accepted_variant with green and a sandhi note" do
      syllables = [
        syllable(0, "你", 3, 2, "no_correction", pinyin: "ni3", score: 88),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 86)
      ]

      policy = evaluate(syllables, ["你", "好"], [3, 3])

      assert [you, hao] = policy.syllables

      assert you.outcome == :accepted_variant
      assert you.policy_outcome == "accepted_variant"
      assert you.color_class == "green"
      assert you.rule_fired == "t3_t3"
      assert you.citation_tone == 3
      assert you.surface_tone == 2
      assert you.expected_tone == 3
      assert you.heard_tone == 2
      assert you.accept_set == [2, 3]
      assert you.overridden? == false
      assert you.label == "Accepted"
      assert you.copy =~ "Third-tone sandhi accepted"
      assert you.copy =~ "3 → 2"
      assert you.copy_zh == "第三声变调正确"
      assert you.style_note == nil

      assert hao.outcome == :exact
      assert hao.color_class == "green"
      assert hao.label == "Correct"
      assert hao.copy == "Correct tone 3."

      assert policy.notes == ["Third-tone sandhi: nǐ hǎo → ní hǎo"]
      assert policy.sandhi_notes == policy.notes

      assert policy.summary.outcome_counts == %{
               exact: 1,
               accepted_variant: 1,
               unclear: 0,
               wrong: 0,
               unassessable: 0
             }

      assert policy.summary.overall_outcome == :accepted_variant
    end

    test "vendor expected matching our surface target is exact with no style note" do
      syllables = [
        syllable(0, "一", 4, 4, "no_correction", pinyin: "yi4", score: 99),
        syllable(1, "起", 3, 3, "no_correction", pinyin: "qi3", score: 99)
      ]

      policy = evaluate(syllables, ["一", "起"], [1, 3])
      [yi, qi] = policy.syllables

      assert yi.outcome == :exact
      assert yi.color_class == "green"
      assert yi.style_note == nil
      assert yi.copy == "Correct tone 4."
      assert qi.outcome == :exact
    end

    test "under-application of sandhi is a soft style note, never wrong" do
      syllables = [
        syllable(0, "你", 3, 3, "no_correction", pinyin: "ni3", score: 88),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 86)
      ]

      policy = evaluate(syllables, ["你", "好"], [3, 3])
      [you, _hao] = policy.syllables

      assert you.outcome == :accepted_variant
      assert you.color_class == "green"
      assert you.style_note == "Citation tone used — the sandhi target here is tone 2."
      assert you.copy =~ "soft style note"
    end

    test "不是: 不 before T4 heard as 2 is accepted_variant with a 不 note" do
      syllables = [
        syllable(0, "不", 4, 2, "no_correction", pinyin: "bu4", score: 92),
        syllable(1, "是", 4, 4, "no_correction", pinyin: "shi4", score: 89)
      ]

      policy = evaluate(syllables, ["不", "是"], [4, 4])
      [bu, shi] = policy.syllables

      assert bu.outcome == :accepted_variant
      assert bu.color_class == "green"
      assert bu.rule_fired == "bu_before_t4"
      assert bu.accept_set == [2, 4]
      assert bu.copy =~ "不 sandhi accepted"
      assert bu.copy_zh == "“不”变调正确"
      assert shi.outcome == :exact
      assert policy.notes == ["不 sandhi: bù shì → bú shì"]
    end

    test "一 override: TonePerfect review of 一 before non-T4 is accepted (no red)" do
      syllables = [
        syllable(0, "一", 1, 4, "review", pinyin: "yi1", score: 55),
        syllable(1, "起", 3, 3, "no_correction", pinyin: "qi3", score: 86)
      ]

      policy = evaluate(syllables, ["一", "起"], [1, 3])
      [yi, qi] = policy.syllables

      assert yi.outcome == :accepted_variant
      assert yi.overridden? == true
      assert yi.color_class == "green"
      assert yi.rule_fired == "yi_before_non_t4"
      assert yi.accept_set == [4, 1]
      assert yi.vendor_decision == "review"
      assert yi.copy =~ "一 sandhi accepted"
      assert qi.outcome == :exact
      assert policy.notes == ["一 sandhi: yī qǐ → yì qǐ"]
      assert policy.summary.outcome_counts.wrong == 0
    end

    test "一 override also accepts citation tone 1 when vendor flags review" do
      syllables = [
        syllable(0, "一", 1, 1, "review", pinyin: "yi1", score: 60),
        syllable(1, "起", 3, 3, "no_correction", pinyin: "qi3", score: 86)
      ]

      policy = evaluate(syllables, ["一", "起"], [1, 3])
      [yi, _qi] = policy.syllables

      assert yi.outcome == :accepted_variant
      assert yi.overridden? == true
      assert yi.color_class == "green"
    end

    test "3+ T3 chain accepts both groupings without red" do
      syllables = [
        syllable(0, "纸", 3, 2, "no_correction", pinyin: "zhi3", score: 85),
        syllable(1, "老", 3, 2, "no_correction", pinyin: "lao3", score: 82),
        syllable(2, "虎", 3, 3, "no_correction", pinyin: "hu3", score: 88)
      ]

      policy = evaluate(syllables, ["纸", "老", "虎"], [3, 3, 3])

      assert Enum.map(policy.syllables, & &1.outcome) == [
               :accepted_variant,
               :accepted_variant,
               :exact
             ]

      assert Enum.all?(policy.syllables, &(&1.color_class == "green"))
      assert policy.summary.outcome_counts.wrong == 0
      assert hd(policy.notes) =~ "Third-tone sandhi: zhǐ lǎo hǔ → zhí láo hǔ"

      alternative = [
        syllable(0, "纸", 3, 3, "no_correction", pinyin: "zhi3", score: 85),
        syllable(1, "老", 3, 2, "no_correction", pinyin: "lao3", score: 82),
        syllable(2, "虎", 3, 3, "no_correction", pinyin: "hu3", score: 88)
      ]

      alt_policy = evaluate(alternative, ["纸", "老", "虎"], [3, 3, 3])

      assert Enum.map(alt_policy.syllables, & &1.outcome) == [
               :accepted_variant,
               :accepted_variant,
               :exact
             ]

      assert Enum.all?(alt_policy.syllables, &(&1.color_class != "red"))
    end

    test "optional neutral (知道) accepts heard 5 as accepted_variant" do
      syllables = [
        syllable(0, "知", 1, 1, "no_correction", pinyin: "zhi1", score: 90),
        syllable(1, "道", 4, 5, "uncertain", pinyin: "dao4", score: 72)
      ]

      policy = evaluate(syllables, ["知", "道"], [1, 4], optional_neutral: [1])
      [zhi, dao] = policy.syllables

      assert zhi.outcome == :exact
      assert dao.outcome == :accepted_variant
      assert dao.overridden? == true
      assert dao.color_class == "green"
      assert dao.rule_fired == "optional_neutral"
      assert dao.copy =~ "Optional neutral tone accepted"
      assert policy.notes == ["Optional neutral tone: dào (or dao)"]
    end

    test "T2 raising and T4 lowering accepted variants are green" do
      raising = [
        syllable(0, "留", 2, 2, "no_correction", pinyin: "liu2", score: 88),
        syllable(1, "学", 2, 1, "uncertain", pinyin: "xue2", score: 70),
        syllable(2, "生", 1, 1, "no_correction", pinyin: "sheng1", score: 90)
      ]

      raising_policy = evaluate(raising, ["留", "学", "生"], [2, 2, 1])
      xue = Enum.at(raising_policy.syllables, 1)

      assert xue.outcome == :accepted_variant
      assert xue.color_class == "green"
      assert xue.rule_fired == "t2_raising"
      assert xue.copy =~ "Tone 2 raised"

      lowering = [
        syllable(0, "计", 4, 4, "no_correction", pinyin: "ji4", score: 88),
        syllable(1, "算", 4, 3, "review", pinyin: "suan4", score: 60),
        syllable(2, "机", 1, 1, "no_correction", pinyin: "ji1", score: 90)
      ]

      lowering_policy = evaluate(lowering, ["计", "算", "机"], [4, 4, 1])
      suan = Enum.at(lowering_policy.syllables, 1)

      assert suan.outcome == :accepted_variant
      assert suan.overridden? == true
      assert suan.color_class == "green"
      assert suan.rule_fired == "t4_lowering"
      assert suan.copy =~ "Tone 4 lowered"
    end
  end

  describe "wrong and unclear outcomes" do
    test "review + heard outside accept set is wrong (red) with expected/heard copy" do
      syllables = [
        syllable(0, "你", 3, 1, "review", pinyin: "ni3", score: 45),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 88)
      ]

      policy = evaluate(syllables, ["你", "好"], [3, 3])
      [you, hao] = policy.syllables

      assert you.outcome == :wrong
      assert you.color_class == "red"
      assert you.label == "Try again"
      assert you.copy == "Expected tone 2 (sandhi from 3), heard tone 1."
      assert you.copy_zh == "期望第2声，听到第1声"
      assert hao.outcome == :exact
      assert policy.summary.overall_outcome == :wrong
    end

    test "uncertain + heard outside accept set is unclear (amber, never red)" do
      syllables = [
        syllable(0, "你", 3, 1, "uncertain", pinyin: "ni3", score: 70),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 88)
      ]

      policy = evaluate(syllables, ["你", "好"], [3, 3])
      [you, _hao] = policy.syllables

      assert you.outcome == :unclear
      assert you.color_class == "amber"
      assert you.label == "Unclear"
      assert you.copy =~ "Not clear enough"
      assert policy.summary.overall_outcome == :unclear
      assert policy.summary.outcome_counts.wrong == 0
      assert Enum.all?(policy.syllables, &(&1.color_class != "red"))
    end

    test "no_correction + heard outside accept set is cautiously unclear, not wrong" do
      syllables = [
        syllable(0, "你", 3, 1, "no_correction", pinyin: "ni3", score: 85),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 88)
      ]

      policy = evaluate(syllables, ["你", "好"], [3, 3])
      you = hd(policy.syllables)

      assert you.outcome == :unclear
      assert you.color_class == "amber"
      assert policy.summary.outcome_counts.wrong == 0
    end

    test "ordinal 一 with over-applied sandhi is wrong with a coach hint" do
      syllables = [
        syllable(0, "第", 4, 4, "no_correction", pinyin: "di4", score: 90),
        syllable(1, "一", 1, 4, "review", pinyin: "yi1", score: 50)
      ]

      policy = evaluate(syllables, ["第", "一"], [4, 1])
      yi = Enum.at(policy.syllables, 1)

      assert yi.outcome == :wrong
      assert yi.color_class == "red"
      assert yi.rule_fired == "yi_ordinal"
      assert yi.heard_tone == 4
      assert yi.coach_hint =~ "citation tone yī"
      assert hd(policy.notes) == "一 keeps citation yī: dì yī"
    end

    test "不 over-application before a non-T4 is wrong with a coach hint" do
      syllables = [
        syllable(0, "不", 4, 2, "review", pinyin: "bu4", score: 40),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 88)
      ]

      policy = evaluate(syllables, ["不", "好"], [4, 3])
      bu = hd(policy.syllables)

      assert bu.outcome == :wrong
      assert bu.color_class == "red"
      assert bu.rule_fired == nil
      assert bu.coach_hint =~ "不 stays bù"
      assert policy.notes == []
    end
  end

  describe "nulls and unassessable results" do
    test "null heard/expected is unclear and never wrong" do
      syllables = [
        syllable(0, "你", nil, nil, nil, pinyin: nil),
        syllable(1, "好", nil, nil, nil, pinyin: nil)
      ]

      policy = evaluate(syllables, ["你", "好"], [3, 3])

      for syllable <- policy.syllables do
        assert syllable.outcome == :unclear
        assert syllable.color_class == "amber"
        assert syllable.heard_tone == nil
        assert syllable.label == "Unclear"
        assert syllable.copy =~ "Not clear enough"
      end

      assert policy.summary.outcome_counts.wrong == 0
    end

    test "missing tone component is handled cautiously" do
      syllable = %{
        index: 0,
        hanzi: "好",
        pinyin: nil,
        score: nil,
        decision: nil,
        tone: nil,
        initial: nil,
        final: nil
      }

      policy = Policy.evaluate(result([syllable]), Sandhi.surface(["好"], [3]))
      [evaluated] = policy.syllables

      assert evaluated.outcome == :unclear
      assert evaluated.color_class == "amber"
    end

    test "unassessable result never scores 0 and keeps surface syllables as unassessable" do
      unassessable_result =
        result([], %{
          assessable?: false,
          reason: "no_speech",
          scores: %{
            overall: nil,
            pronunciation: nil,
            initial: nil,
            final: nil,
            tone: nil,
            fluency: nil,
            integrity: nil
          },
          credits: 0
        })

      policy = Policy.evaluate(unassessable_result, Sandhi.surface(["你", "好"], [3, 3]))

      assert length(policy.syllables) == 2

      for syllable <- policy.syllables do
        assert syllable.outcome == :unassessable
        assert syllable.policy_outcome == "unassessable"
        assert syllable.color_class == "slate"
        assert syllable.label == "Not assessable"
        assert syllable.copy == "We didn't hear anything — check your mic and try again."
        assert syllable.copy_zh == "无法评估，请再试一次"
      end

      assert policy.notes == []

      assert policy.summary.assessable? == false
      assert policy.summary.reason == "no_speech"
      assert policy.summary.overall_outcome == :unassessable
      assert policy.summary.outcome_counts.unassessable == 2
      assert policy.summary.outcome_counts.wrong == 0

      for dimension <- Map.values(policy.summary.dimensions) do
        assert dimension.score == nil
        assert dimension.decision == nil
        assert dimension.color_class == "slate"
      end
    end

    test "unassessable result with syllables marks each syllable unassessable" do
      unassessable_result =
        result([syllable(0, "好", 3, 3, "no_correction", pinyin: "hao3", score: 80)], %{
          assessable?: false,
          reason: "different_content",
          scores: %{}
        })

      policy = Policy.evaluate(unassessable_result, Sandhi.surface(["好"], [3]))
      [evaluated] = policy.syllables

      assert evaluated.outcome == :unassessable
      assert evaluated.color_class == "slate"
      assert evaluated.copy =~ "different text"
      assert policy.summary.overall_outcome == :unassessable
    end

    test "missing surface list falls back to result citation tones" do
      syllables = [
        syllable(0, "你", 3, 3, "no_correction", pinyin: "ni3", score: 88),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 86)
      ]

      policy = Policy.evaluate(result(syllables), [])

      assert Enum.map(policy.syllables, & &1.outcome) == [:exact, :exact]
      assert policy.notes == []
    end
  end

  describe "summary, notes and UI helpers" do
    test "summary maps scores, dimension bands and worst-dimension tip" do
      syllables = [
        syllable(0, "你", 3, 2, "no_correction", pinyin: "ni3", score: 88),
        syllable(1, "好", 3, 3, "no_correction", pinyin: "hao3", score: 86)
      ]

      policy =
        evaluate(syllables, ["你", "好"], [3, 3], [], %{
          scores: %{
            overall: 86,
            pronunciation: 86,
            initial: 91,
            final: 89,
            tone: 72,
            fluency: 90,
            integrity: 96
          }
        })

      summary = policy.summary

      assert summary.provider == "toneperfect"
      assert summary.model_version == "test-model"
      assert summary.engine_route == "primary"
      assert summary.test? == true
      assert summary.assessable? == true

      assert summary.scores == %{
               overall: 86,
               pronunciation: 86,
               initial: 91,
               final: 89,
               tone: 72,
               fluency: 90,
               integrity: 96
             }

      assert summary.dimensions.tone == %{
               score: 72,
               decision: "uncertain",
               color_class: "amber"
             }

      assert summary.dimensions.overall == %{
               score: 86,
               decision: "no_correction",
               color_class: "green"
             }

      assert summary.worst_dimension == :tone
      assert summary.worst_tip =~ "tone shape"

      assert map_size(summary.outcome_counts) == 5
      assert summary.outcome_counts.exact == 1
      assert summary.outcome_counts.accepted_variant == 1
    end

    test "accepts the full Sandhi.surface map as surface input" do
      syllables = [syllable(0, "好", 3, 3, "no_correction", pinyin: "hao3", score: 88)]
      surface_map = Sandhi.surface(["好"], [3])

      policy = Policy.evaluate(result(syllables), surface_map)

      assert [%{outcome: :exact}] = policy.syllables
    end

    test "decision band helpers use 80/65 thresholds and never colour accepted/unclear red" do
      assert Policy.decision_for_score(100) == "no_correction"
      assert Policy.decision_for_score(80) == "no_correction"
      assert Policy.decision_for_score(79) == "uncertain"
      assert Policy.decision_for_score(65) == "uncertain"
      assert Policy.decision_for_score(64) == "review"
      assert Policy.decision_for_score(0) == "review"
      assert Policy.decision_for_score(nil) == nil

      assert Policy.color_class("no_correction") == "green"
      assert Policy.color_class("uncertain") == "amber"
      assert Policy.color_class("review") == "red"
      assert Policy.color_class(:exact) == "green"
      assert Policy.color_class(:accepted_variant) == "green"
      assert Policy.color_class(:unclear) == "amber"
      assert Policy.color_class(:unassessable) == "slate"
      assert Policy.color_class(:wrong) == "red"
      assert Policy.color_class(nil) == "slate"

      assert Policy.decision_color_class("review") == "red"
      assert Policy.color_class_for_score(85) == "green"
      assert Policy.color_class_for_score(70) == "amber"
      assert Policy.color_class_for_score(50) == "red"
      assert Policy.color_class_for_score(nil) == "slate"
    end

    test "unassessable copy covers known reasons" do
      assert Policy.unassessable_copy("no_speech") =~ "didn't hear anything"
      assert Policy.unassessable_copy(:no_audio) =~ "didn't hear anything"
      assert Policy.unassessable_copy("too_short") =~ "too short"
      assert Policy.unassessable_copy("different_content") =~ "different text"
      assert Policy.unassessable_copy("incomplete_reading") =~ "whole text"
      assert Policy.unassessable_copy("unsupported_phonetic_symbols") =~ "speaking clearly"
      assert Policy.unassessable_copy("unknown_reason") =~ "couldn't assess"
      assert Policy.unassessable_copy(nil) =~ "couldn't assess"
    end
  end
end
