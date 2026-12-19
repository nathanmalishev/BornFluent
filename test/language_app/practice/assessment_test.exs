defmodule LanguageApp.Practice.AssessmentTest do
  use ExUnit.Case, async: false

  alias LanguageApp.Practice.Assessment
  alias LanguageApp.Practice.Assessment.{Fake, TonePerfect}

  describe "adapter resolution and config" do
    test "resolves opts then config then TonePerfect" do
      assert Assessment.adapter(adapter: TonePerfect) == TonePerfect
      assert Assessment.adapter([]) == Fake
      assert Assessment.adapter(adapter: Fake) == Fake
    end

    test "config has TonePerfect defaults and the test Fake adapter" do
      cfg = Assessment.config()

      assert cfg[:adapter] == Fake
      assert is_binary(cfg[:base_url])
      assert String.starts_with?(cfg[:base_url], "http")
      assert cfg[:open_timeout_ms] == 10_000
      assert cfg[:receive_timeout_ms] == 30_000
      assert cfg[:retry_count] == 1
      assert is_binary(cfg[:user_agent])
    end
  end

  describe "Assessment.assess/3" do
    setup do
      start_supervised!(Fake)
      Fake.reset()
      :ok
    end

    test "dispatches to the configured Fake adapter by default in test" do
      assert {:ok, result} = Assessment.assess("audio-bytes", "你好")

      assert result.provider == "toneperfect"
      assert result.assessable? == true
      assert Enum.map(result.syllables, & &1.hanzi) == ["你", "好"]
      assert [%{text: "你好", opts: []}] = Fake.calls()
    end

    test "scripted responses are consumed in order and calls are recorded" do
      Fake.set(
        assess: [
          Fake.fixture(:bushi),
          Fake.error_fixture(:rate_limit),
          %{scores: %{overall: 55, pronunciation: nil}}
        ]
      )

      assert {:ok, bushi} = Assessment.assess("a", "不是", adapter: Fake, task: "isolated_word")
      assert Enum.map(bushi.syllables, & &1.hanzi) == ["不", "是"]

      assert {:error, {:toneperfect, :rate_limit, %{status: 429, code: "rate_limit"}}} =
               Assessment.assess("b", "不是", adapter: Fake)

      assert {:ok, generic} = Assessment.assess("c", "不是", adapter: Fake)
      assert generic.provider == "fake"
      assert generic.scores.overall == 55
      assert generic.scores.tone == nil

      calls = Fake.calls()
      assert length(calls) == 3
      assert Enum.map(calls, & &1.audio) == ["a", "b", "c"]
      assert Enum.map(calls, & &1.text) == ["不是", "不是", "不是"]
      assert hd(calls).opts[:task] == "isolated_word"
    end

    test "supports 3-arity and 2-arity scripted functions" do
      Fake.set(
        assess: fn audio, text, opts -> {:ok, %{request_id: "#{audio}:#{text}:#{opts[:tag]}"}} end
      )

      assert {:ok, %{request_id: "x:你好:one"}} =
               Assessment.assess("x", "你好", adapter: Fake, tag: "one")

      Fake.set(assess: fn text, _opts -> {:ok, %{request_id: "text:" <> text}} end)

      assert {:ok, %{request_id: "text:你好"}} =
               Assessment.assess("x", "你好", adapter: Fake)
    end
  end

  describe "Assessment.Fake" do
    setup do
      start_supervised!(Fake)
      Fake.reset()
      :ok
    end

    test "defaults to realistic 你好 and 不是 fixtures and a generic Hanzi result" do
      assert {:ok, nihao} = Assessment.assess("audio", "你好", adapter: Fake)
      assert nihao.duration_ms == 1000
      assert nihao.credits == 1
      assert nihao.test? == true

      assert nihao.scores == %{
               overall: 86,
               pronunciation: 86,
               initial: 91,
               final: 89,
               tone: 88,
               fluency: 90,
               integrity: 96
             }

      assert [you, hao] = nihao.syllables
      assert {you.hanzi, you.pinyin} == {"你", "ni3"}
      assert {you.start_ms, you.end_ms} == {200, 480}
      assert you.tone.expected == 3
      assert you.tone.heard == 2
      assert you.tone.score == 93
      assert you.tone.decision == "no_correction"
      assert length(you.tone.alternatives) == 5
      assert hao.tone.expected == 3
      assert hao.tone.heard == 3
      assert hao.tone.score == 90

      assert {:ok, bushi} = Assessment.assess("audio", "不是", adapter: Fake)
      assert [bu, shi] = bushi.syllables
      assert {bu.tone.expected, bu.tone.heard} == {4, 2}
      assert bu.tone.decision == "no_correction"
      assert {shi.tone.expected, shi.tone.heard} == {4, 4}

      assert {:ok, generic} = Assessment.assess("audio", "妈妈", adapter: Fake)
      assert Enum.map(generic.syllables, & &1.hanzi) == ["妈", "妈"]
      assert Enum.all?(generic.syllables, &(&1.decision == "no_correction"))
    end

    test "exposes decision-band, unassessable and error fixtures" do
      assert Fake.fixture(:uncertain).syllables |> Enum.map(& &1.tone.decision) == [
               "uncertain",
               "uncertain"
             ]

      assert Fake.fixture(:review).syllables |> Enum.map(& &1.tone.decision) == [
               "review",
               "review"
             ]

      unassessable = Fake.fixture(:unassessable)
      assert unassessable.assessable? == false
      assert unassessable.reason == "no_speech"
      assert unassessable.syllables == []
      assert Enum.all?(Map.values(unassessable.scores), &is_nil/1)

      assert Fake.error_fixture(:insufficient_credits) ==
               {:error,
                {:toneperfect, :insufficient_credits,
                 %{status: 402, code: "insufficient_credits", message: "Insufficient credits"}}}

      assert Fake.error_fixture(:not_configured) ==
               {:error, {:toneperfect, :not_configured}}
    end

    test "reset clears scripts and calls" do
      Fake.set(assess: [Fake.fixture(:bushi)])
      assert {:ok, _} = Assessment.assess("a", "你好", adapter: Fake)
      assert length(Fake.calls()) == 1

      Fake.reset()
      assert Fake.calls() == []

      assert {:ok, %{request_id: "fake-nihao"}} =
               Assessment.assess("a", "你好", adapter: Fake)
    end

    test "works without a running Agent using the deterministic default" do
      assert {:ok, %{request_id: "fake-nihao"}} =
               Fake.assess("audio", "你好", [])
    end
  end
end
