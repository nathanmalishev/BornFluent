defmodule LanguageApp.PracticeTest do
  use LanguageApp.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog

  alias LanguageApp.Library
  alias LanguageApp.Practice

  alias LanguageApp.Practice.{
    Assessment,
    Assessment.TonePerfect,
    Attempt,
    ReferenceContour,
    Sandhi,
    SyllableResult
  }

  alias LanguageApp.Practice.Policy
  alias LanguageApp.Repo

  defp finish_nihao(attempt) do
    normalized = Assessment.Fake.fixture(:nihao)
    surface = Sandhi.surface(["你", "好"], [3, 3])
    policy = Policy.evaluate(normalized, surface)

    Practice.finish_attempt(attempt, normalized, policy, %{
      actual_contour: [%{"t_ms" => 0, "f0" => 120.0}, %{"t_ms" => 20, "f0" => 125.0}]
    })
  end

  describe "schemas and changesets" do
    test "user/target ids and attempt_id are not cast from external params" do
      attempt_changeset =
        Attempt.create_changeset(
          %Attempt{user_id: 1},
          %{
            user_id: 999,
            dictionary_entry_id: 888,
            sentence_id: 777,
            kind: "word",
            text: "你好",
            provider: "toneperfect",
            idempotency_key: "idem-1"
          }
        )

      refute Map.has_key?(attempt_changeset.changes, :user_id)
      refute Map.has_key?(attempt_changeset.changes, :dictionary_entry_id)
      refute Map.has_key?(attempt_changeset.changes, :sentence_id)

      syllable_changeset =
        SyllableResult.changeset(
          %SyllableResult{attempt_id: 5},
          %{attempt_id: 999, index: 0, hanzi: "你", policy_outcome: "exact"}
        )

      refute Map.has_key?(syllable_changeset.changes, :attempt_id)
      assert syllable_changeset.valid?
    end

    test "attempt changeset validates kind and required fields" do
      assert {:error, changeset} =
               %Attempt{user_id: 1}
               |> Attempt.create_changeset(%{
                 kind: "paragraph",
                 text: "",
                 provider: "toneperfect",
                 idempotency_key: "k"
               })
               |> Repo.insert()

      errors = errors_on(changeset)
      assert Map.has_key?(errors, :kind)
      assert Map.has_key?(errors, :text)

      assert {:error, changeset} =
               %Attempt{user_id: 1}
               |> Attempt.create_changeset(%{
                 kind: "word",
                 text: "你好",
                 provider: "toneperfect",
                 idempotency_key: ""
               })
               |> Repo.insert()

      assert Map.has_key?(errors_on(changeset), :idempotency_key)
    end
  end

  describe "attempts and JSON round-trip" do
    test "start_attempt creates a pending attempt and finish_attempt persists JSON + syllables atomically" do
      user = user_fixture()

      entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          hsk_level: 1
        })

      assert {:ok, attempt} = Practice.start_attempt(user.id, :word, entry)

      assert attempt.id
      assert attempt.user_id == user.id
      assert attempt.kind == "word"
      assert attempt.dictionary_entry_id == entry.id
      assert attempt.sentence_id == nil
      assert attempt.text == "你好"
      assert attempt.pinyin == "nǐ hǎo"
      assert attempt.task == "isolated_word"
      assert attempt.provider == "toneperfect"
      assert attempt.idempotency_key =~ ~r/^[0-9a-f-]{36}$/
      assert attempt.is_test == false
      assert attempt.assessable == nil
      assert attempt.warnings == []
      assert attempt.scores == %{}
      assert attempt.raw_result == %{}
      assert attempt.actual_contour == nil

      assert {:ok, finished} = finish_nihao(attempt)

      assert finished.assessable == true
      assert finished.is_test == true
      assert finished.provider == "toneperfect"
      assert finished.provider_request_id == "fake-nihao"
      assert finished.model_version == "fake-2026-01"
      assert finished.engine_route == "primary"
      assert finished.duration_ms == 1000
      assert finished.credits == 1
      assert finished.latency_ms == 0
      assert finished.reason == nil
      assert finished.warnings == []

      # JSON maps come back with string keys after a DB round-trip.
      assert finished.scores["overall"] == 86
      assert finished.scores["pronunciation"] == 86
      assert finished.scores["tone"] == 88
      assert finished.scores["integrity"] == 96
      assert finished.raw_result["fake"] == true
      assert finished.raw_result["fixture"] == "nihao"

      assert [%{"t_ms" => 0, "f0" => 120.0}, %{"t_ms" => 20, "f0" => 125.0}] =
               finished.actual_contour

      assert [you, hao] = finished.syllable_results

      assert you.attempt_id == attempt.id
      assert you.index == 0
      assert you.hanzi == "你"
      assert you.citation_pinyin == "nǐ"
      assert you.surface_pinyin == "ní"
      assert you.expected_tone == 3
      assert you.heard_tone == 2
      assert you.accept_set == [2, 3]
      assert you.rule_fired == "t3_t3"
      assert you.tone_score == 93.0
      assert you.tone_decision == "no_correction"
      assert you.tone_confidence == "high"
      assert you.policy_outcome == "accepted_variant"
      assert you.initial_expected == "n"
      assert you.initial_heard == "n"
      assert you.initial_score == 92.0
      assert you.initial_decision == "no_correction"
      assert you.final_expected == "i"
      assert you.final_heard == "i"
      assert you.final_score == 90.0
      assert you.final_decision == "no_correction"
      assert you.start_ms == 200
      assert you.end_ms == 480

      assert [%{"label" => 2, "probability" => 0.68} | _] = you.alternatives

      assert hao.index == 1
      assert hao.hanzi == "好"
      assert hao.citation_pinyin == "hǎo"
      assert hao.surface_pinyin == "hǎo"
      assert hao.expected_tone == 3
      assert hao.heard_tone == 3
      assert hao.policy_outcome == "exact"
      assert hao.start_ms == 500
      assert hao.end_ms == 780

      reloaded = Repo.get!(Attempt, attempt.id)
      assert reloaded.assessable == true
      assert reloaded.scores["overall"] == 86
      assert reloaded.raw_result["fake"] == true
      assert [%{"t_ms" => 0, "f0" => 120.0} | _] = reloaded.actual_contour

      fetched = Practice.get_attempt(user.id, attempt.id)
      assert fetched.id == attempt.id
      assert Enum.map(fetched.syllable_results, & &1.hanzi) == ["你", "好"]

      other_user = user_fixture()
      assert Practice.get_attempt(other_user.id, attempt.id) == nil
      assert Practice.get_attempt(user.id, 999_999) == nil
      assert Practice.get_attempt("bad", attempt.id) == nil
    end

    test "finish_attempt rolls back the attempt update when a syllable insert fails" do
      user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})
      {:ok, attempt} = Practice.start_attempt(user.id, "word", entry)

      normalized = Assessment.Fake.fixture(:nihao)

      syllable = %{
        index: 0,
        hanzi: "你",
        citation_pinyin: "nǐ",
        surface_pinyin: "ní",
        expected_tone: 3,
        heard_tone: 2,
        accept_set: [2, 3],
        policy_outcome: "accepted_variant",
        start_ms: 200,
        end_ms: 480
      }

      assert_raise Ecto.InvalidChangesetError, fn ->
        Practice.finish_attempt(attempt, normalized, %{syllables: [syllable, syllable]})
      end

      reloaded = Repo.get!(Attempt, attempt.id)
      assert reloaded.assessable == nil
      assert reloaded.model_version == nil
      assert reloaded.scores == %{}

      assert Repo.aggregate(from(s in SyllableResult, where: s.attempt_id == ^attempt.id), :count) ==
               0
    end

    test "start_attempt supports sentence targets, attrs overrides and rejects invalid targets" do
      user = user_fixture()
      story = story_with_content_fixture()
      sentence = story.chapters |> hd() |> Map.get(:sentences) |> hd()

      assert {:ok, attempt} =
               Practice.start_attempt(user.id, "sentence", sentence,
                 idempotency_key: "my-key",
                 is_test: true,
                 task: "general"
               )

      assert attempt.kind == "sentence"
      assert attempt.sentence_id == sentence.id
      assert attempt.dictionary_entry_id == nil
      assert attempt.text == "你好世界。"
      assert attempt.pinyin == "nǐ hǎo shì jiè."
      assert attempt.task == "general"
      assert attempt.idempotency_key == "my-key"
      assert attempt.is_test == true

      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo"})

      assert {:error, :invalid_kind} = Practice.start_attempt(user.id, :paragraph, entry)
      assert {:error, :invalid_target} = Practice.start_attempt(user.id, "word", %{id: nil})
      assert {:error, :invalid_user} = Practice.start_attempt("bad", "word", entry)
      assert {:error, :invalid_target} = Practice.start_attempt(user.id, "sentence", %{id: nil})
    end

    test "list_attempts is scoped by user, ordered newest first, filterable by kind and preloadable" do
      user = user_fixture()
      other_user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})

      story = story_with_content_fixture()
      sentence = story.chapters |> hd() |> Map.get(:sentences) |> hd()

      {:ok, first} = Practice.start_attempt(user.id, "word", entry)
      {:ok, second} = Practice.start_attempt(user.id, "sentence", sentence)
      {:ok, other} = Practice.start_attempt(other_user.id, "word", entry)
      {:ok, finished} = finish_nihao(first)

      assert finished.id == first.id

      assert [newest, oldest] = Practice.list_attempts(user.id)
      assert newest.id == second.id
      assert oldest.id == first.id

      assert [word_attempt] = Practice.list_attempts(user.id, kind: "word")
      assert word_attempt.id == first.id

      assert [sentence_attempt] = Practice.list_attempts(user.id, kind: :sentence)
      assert sentence_attempt.id == second.id

      assert [%Attempt{id: limited_id}] = Practice.list_attempts(user.id, limit: 1)
      assert limited_id == second.id

      assert [] = Practice.list_attempts(user.id, kind: "paragraph")

      assert [%Attempt{id: preloaded_id, syllable_results: syllable_results}] =
               Practice.list_attempts(user.id, kind: "word", preload: true)

      assert preloaded_id == first.id
      assert Enum.map(syllable_results, & &1.hanzi) == ["你", "好"]

      assert [only_other] = Practice.list_attempts(other_user.id)
      assert only_other.id == other.id
      assert Practice.list_attempts("bad") == []
    end
  end

  describe "practice words" do
    test "list_practice_words filters by HSK level, orders by frequency/id and honors limit" do
      later =
        dictionary_entry_fixture(%{
          simplified: "后",
          pinyin: "hòu",
          hsk_level: 1,
          frequency_rank: 2
        })

      first =
        dictionary_entry_fixture(%{
          simplified: "先",
          pinyin: "xiān",
          hsk_level: 1,
          frequency_rank: 1
        })

      unranked =
        dictionary_entry_fixture(%{
          simplified: "无",
          pinyin: "wú",
          hsk_level: 1,
          frequency_rank: nil
        })

      other_level =
        dictionary_entry_fixture(%{
          simplified: "二",
          pinyin: "èr",
          hsk_level: 2,
          frequency_rank: 3
        })

      assert [^first, ^later] = Practice.list_practice_words(1, limit: 2)
      assert [^first, ^later, ^unranked] = Practice.list_practice_words("1")
      assert Practice.list_practice_words(1) == [first, later, unranked]

      all = Practice.list_practice_words(nil)
      assert Enum.map(all, & &1.id) == [first.id, later.id, other_level.id, unranked.id]

      assert Practice.list_practice_words(9) == []
      assert Practice.list_practice_words("not-a-level") == []

      assert Practice.get_practice_word(first.id).id == first.id
      assert Practice.get_practice_word(999_999) == nil
      assert Practice.get_practice_word("bad") == nil
    end
  end

  describe "practice sentences" do
    test "list/get only published non-custom stories, filter by level, preload context and tokens" do
      published_story = story_with_content_fixture(%{hsk_level: 1})
      published_chapter = hd(published_story.chapters)
      published_sentence = hd(published_chapter.sentences)

      {:ok, published_sentence} =
        Library.update_sentence(published_sentence, %{audio_url: "audio/lesson/test.mp3"})

      draft_story = story_fixture(%{status: "draft", hsk_level: 1})
      draft_chapter = chapter_fixture(draft_story)
      draft_sentence = sentence_fixture(draft_chapter, %{zh_text: "草稿。"})

      custom_story = story_fixture(%{status: "published", source: "custom", hsk_level: 1})
      custom_chapter = chapter_fixture(custom_story)
      custom_sentence = sentence_fixture(custom_chapter, %{zh_text: "自定义。"})

      level_two_story = story_fixture(%{status: "published", hsk_level: 2})
      level_two_chapter = chapter_fixture(level_two_story)

      level_two_sentence =
        sentence_fixture(level_two_chapter, %{
          zh_text: "二级。",
          pinyin: "èr jí.",
          en_text: "Level two."
        })

      level_one = Practice.list_practice_sentences(1)
      assert Enum.map(level_one, & &1.id) == [published_sentence.id]
      [sentence] = level_one

      assert sentence.audio_url == "audio/lesson/test.mp3"
      assert %LanguageApp.Library.Chapter{} = sentence.chapter
      assert %LanguageApp.Library.Story{} = sentence.chapter.story
      assert sentence.chapter.story.id == published_story.id
      assert Enum.map(sentence.tokens, & &1.surface) == ["你好", "世界"]
      assert Enum.map(sentence.tokens, & &1.position) == [0, 1]

      all = Practice.list_practice_sentences(nil)
      assert Enum.map(all, & &1.id) == [published_sentence.id, level_two_sentence.id]

      assert Enum.map(Practice.list_practice_sentences("2"), & &1.id) == [level_two_sentence.id]

      assert Enum.map(Practice.list_practice_sentences(nil, limit: 1), & &1.id) == [
               published_sentence.id
             ]

      assert Practice.list_practice_sentences(9) == []

      assert Enum.map(
               Practice.list_practice_sentences(nil, story_id: published_story.id),
               & &1.id
             ) ==
               [published_sentence.id]

      assert Enum.map(
               Practice.list_practice_sentences(nil, story_id: level_two_story.id),
               & &1.id
             ) ==
               [level_two_sentence.id]

      assert Practice.list_practice_sentences(nil, story_id: draft_story.id) == []
      assert Practice.list_practice_sentences(nil, story_id: custom_story.id) == []
      assert Practice.list_practice_sentences(nil, story_id: "bad") == []

      fetched = Practice.get_practice_sentence(published_sentence.id)
      assert fetched.id == published_sentence.id
      assert fetched.chapter.story.id == published_story.id
      assert Enum.map(fetched.tokens, & &1.surface) == ["你好", "世界"]

      assert Practice.get_practice_sentence(draft_sentence.id) == nil
      assert Practice.get_practice_sentence(custom_sentence.id) == nil
      assert Practice.get_practice_sentence(level_two_sentence.id).id == level_two_sentence.id
      assert Practice.get_practice_sentence(999_999) == nil
      assert Practice.get_practice_sentence("bad") == nil
    end
  end

  describe "reference contours and target syllables" do
    test "upsert_reference_contour creates then updates the same row and stores JSON" do
      attrs = %{
        target_kind: "word",
        target_key: "dictionary_entry:123",
        text: "你好",
        pinyin_numeric: "ni3 hao3",
        voice: "zh-CN-XiaoxiaoNeural",
        audio_storage_key: "audio/words/123.mp3",
        duration_ms: 900,
        syllables: [
          %{
            index: 0,
            hanzi: "你",
            citation_tone: 3,
            surface_tone: 2,
            accept_set: [2, 3],
            start_ms: 0,
            end_ms: 400
          }
        ],
        contour: %{"points" => [[0, 1.0], [400, 2.0]]}
      }

      assert {:ok, contour} = Practice.upsert_reference_contour(attrs)
      assert contour.id
      assert contour.target_kind == "word"
      assert contour.target_key == "dictionary_entry:123"
      assert contour.text == "你好"
      assert contour.pinyin_numeric == "ni3 hao3"
      assert contour.audio_storage_key == "audio/words/123.mp3"
      assert contour.duration_ms == 900

      reloaded = Practice.get_reference_contour("word", "dictionary_entry:123")
      assert reloaded.id == contour.id
      assert reloaded.voice == "zh-CN-XiaoxiaoNeural"
      assert [%{"hanzi" => "你", "accept_set" => [2, 3]}] = reloaded.syllables
      assert reloaded.contour == %{"points" => [[0, 1.0], [400, 2.0]]}

      updated_attrs = %{
        attrs
        | text: "你好呀",
          voice: "zh-CN-YunxiNeural",
          duration_ms: 1200
      }

      assert {:ok, updated} = Practice.upsert_reference_contour(updated_attrs)
      assert updated.id == contour.id
      assert updated.text == "你好呀"
      assert updated.voice == "zh-CN-YunxiNeural"
      assert updated.duration_ms == 1200

      assert Repo.aggregate(ReferenceContour, :count) == 1

      assert Practice.get_reference_contour(:word, "dictionary_entry:123").id == contour.id
      assert Practice.get_reference_contour("sentence", "dictionary_entry:123") == nil
      assert Practice.get_reference_contour("invalid", "dictionary_entry:123") == nil
      assert Practice.get_reference_contour("word", 123) == nil
      assert Practice.get_reference_contour("word", "") == nil

      assert {:error, changeset} =
               Practice.upsert_reference_contour(%{
                 target_kind: "paragraph",
                 target_key: "x",
                 text: "x"
               })

      assert Map.has_key?(errors_on(changeset), :target_kind)
    end

    test "ensure_target_syllables prefers cached reference contour syllables" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          hsk_level: 1
        })

      key = "dictionary_entry:#{entry.id}"

      cached = [
        %{
          "index" => 0,
          "hanzi" => "你",
          "citation_pinyin" => "nǐ",
          "citation_tone" => 3,
          "surface_tone" => 4,
          "accept_set" => [4, 3],
          "rule_fired" => "cached_rule",
          "start_ms" => 100,
          "end_ms" => 300
        }
      ]

      assert {:ok, _contour} =
               Practice.upsert_reference_contour(%{
                 target_kind: "word",
                 target_key: key,
                 text: "你好",
                 syllables: cached
               })

      assert {:ok, [syllable]} = Practice.ensure_target_syllables("word", entry)

      assert syllable == %{
               index: 0,
               hanzi: "你",
               citation_pinyin: "nǐ",
               citation_tone: 3,
               surface_tone: 4,
               accept_set: [4, 3],
               rule_fired: "cached_rule",
               start_ms: 100,
               end_ms: 300
             }
    end

    test "ensure_target_syllables computes word targets with Sandhi without writing contours" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "不是",
          pinyin: "bùshì",
          hsk_level: 1
        })

      before_count = Repo.aggregate(ReferenceContour, :count)

      assert {:ok, [bu, shi]} = Practice.ensure_target_syllables(:word, entry)

      assert bu == %{
               index: 0,
               hanzi: "不",
               citation_pinyin: "bù",
               citation_tone: 4,
               surface_tone: 2,
               accept_set: [2, 4],
               rule_fired: "bu_before_t4",
               start_ms: nil,
               end_ms: nil
             }

      assert shi == %{
               index: 1,
               hanzi: "是",
               citation_pinyin: "shì",
               citation_tone: 4,
               surface_tone: 4,
               accept_set: [4],
               rule_fired: nil,
               start_ms: nil,
               end_ms: nil
             }

      assert Repo.aggregate(ReferenceContour, :count) == before_count

      invalid_entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "xyz",
          hsk_level: 1
        })

      assert {:error, _reason} = Practice.ensure_target_syllables("word", invalid_entry)
      assert {:error, :invalid_target} = Practice.ensure_target_syllables("word", %{id: nil})
      assert {:error, :invalid_target} = Practice.ensure_target_syllables("unknown", entry)
    end

    test "ensure_target_syllables computes sentence targets from tokens and token spans" do
      story = story_with_content_fixture(%{hsk_level: 1})
      sentence = story.chapters |> hd() |> Map.get(:sentences) |> hd()

      assert {:ok, syllables} = Practice.ensure_target_syllables("sentence", sentence)

      assert Enum.map(syllables, & &1.hanzi) == ["你", "好", "世", "界"]
      assert Enum.map(syllables, & &1.citation_pinyin) == ["nǐ", "hǎo", "shì", "jiè"]
      assert Enum.map(syllables, & &1.citation_tone) == [3, 3, 4, 4]
      assert Enum.map(syllables, & &1.surface_tone) == [2, 3, 4, 4]
      assert Enum.map(syllables, & &1.accept_set) == [[2, 3], [3], [4, 3], [4]]
      assert Enum.map(syllables, & &1.rule_fired) == ["t3_t3", nil, "t4_lowering", nil]

      assert Enum.map(syllables, &{&1.start_ms, &1.end_ms}) == [
               {0, 200},
               {200, 400},
               {400, 600},
               {600, 800}
             ]
    end

    test "ensure_target_syllables falls back to sentence text/pinyin when token pinyin is missing" do
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好。",
          pinyin: "nǐ hǎo.",
          en_text: "Hello."
        })

      token_fixture(sentence, %{
        surface: "你好",
        pinyin: "",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 400
      })

      sentence = Practice.get_practice_sentence(sentence.id)

      assert {:ok, [you, hao]} = Practice.ensure_target_syllables("sentence", sentence)

      assert {you.hanzi, you.citation_pinyin, you.surface_tone, you.start_ms, you.end_ms} ==
               {"你", "nǐ", 2, nil, nil}

      assert {hao.hanzi, hao.citation_pinyin, hao.surface_tone, hao.rule_fired} ==
               {"好", "hǎo", 3, nil}
    end
  end

  describe "sentence character mapping and targets" do
    test "maps result syllables onto Hanzi grapheme indexes and token spans (punctuation skipped)" do
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好，世界！",
          pinyin: "nǐ hǎo, shì jiè!",
          en_text: "Hello, world!",
          audio_url: "audio/lesson/sentence.mp3"
        })

      token_fixture(sentence, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 400
      })

      token_fixture(sentence, %{
        position: 1,
        surface: "世界",
        pinyin: "shì jiè",
        char_start: 3,
        char_end: 5,
        start_ms: 400,
        end_ms: 800
      })

      sentence = Practice.get_practice_sentence(sentence.id)
      result = Assessment.Fake.fixture(:sentence_nihao)

      assert {:ok, [c0, c1, c2, c3]} = Practice.sentence_character_map(sentence, result)

      assert Enum.map([c0, c1, c2, c3], & &1.index) == [0, 1, 2, 3]
      assert Enum.map([c0, c1, c2, c3], & &1.hanzi) == ["你", "好", "世", "界"]
      assert Enum.map([c0, c1, c2, c3], & &1.grapheme_index) == [0, 1, 3, 4]
      assert Enum.map([c0, c1, c2, c3], & &1.token_surface) == ["你好", "你好", "世界", "世界"]
      assert Enum.map([c0, c1, c2, c3], & &1.token_position) == [0, 0, 1, 1]
      assert Enum.map([c0, c1, c2, c3], & &1.token_start_ms) == [0, 0, 400, 400]
      assert Enum.map([c0, c1, c2, c3], & &1.token_end_ms) == [400, 400, 800, 800]
      assert c0.syllable.hanzi == "你"
      assert c2.token_id == c3.token_id
      refute c0.token_id == c2.token_id

      assert {:error, {:mismatch, 4, 3}} =
               Practice.sentence_character_map(sentence, %{
                 syllables: Enum.take(result.syllables, 3)
               })

      assert {:error, {:mismatch, 4, 0}} =
               Practice.sentence_character_map(sentence, %{syllables: []})
    end

    test "sentence_target_syllables uses token pinyin + Sandhi surface targets" do
      story = story_with_content_fixture(%{hsk_level: 1})
      sentence = story.chapters |> hd() |> Map.get(:sentences) |> hd()

      assert {:ok, [you, hao, shi, jie]} = Practice.sentence_target_syllables(sentence)

      assert Enum.map([you, hao, shi, jie], & &1.hanzi) == ["你", "好", "世", "界"]
      assert Enum.map([you, hao, shi, jie], & &1.citation_tone) == [3, 3, 4, 4]
      assert Enum.map([you, hao, shi, jie], & &1.surface_tone) == [2, 3, 4, 4]
      assert you.accept_set == [2, 3]
      assert you.rule_fired == "t3_t3"
      assert Practice.sentence_target_syllables(%{}) == {:error, :invalid_target}
    end

    test "assess_sentence persists sentence_id and returns mapped characters" do
      start_supervised!(Assessment.Fake)
      Assessment.Fake.reset()
      user = user_fixture()

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好，世界！",
          pinyin: "nǐ hǎo, shì jiè!",
          en_text: "Hello, world!"
        })

      token_fixture(sentence, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        char_start: 0,
        char_end: 2
      })

      token_fixture(sentence, %{
        position: 1,
        surface: "世界",
        pinyin: "shì jiè",
        char_start: 3,
        char_end: 5
      })

      sentence = Practice.get_practice_sentence(sentence.id)

      assert {:ok, payload} =
               Practice.assess_sentence(user, sentence, "audio", "sentence.webm", "audio/webm")

      assert payload.kind == "sentence"
      assert payload.sentence_id == sentence.id
      assert payload.text == "你好，世界！"
      assert payload.scores["fluency"] == 89
      assert length(payload.characters) == 4
      assert Enum.map(payload.characters, & &1.grapheme_index) == [0, 1, 3, 4]

      attempt = Practice.get_attempt(user.id, payload.attempt_id)
      assert attempt.sentence_id == sentence.id
      assert attempt.kind == "sentence"
      assert length(attempt.syllable_results) == 4

      view = Practice.result_for_attempt(attempt)
      assert view.kind == "sentence"
      assert length(view.characters) == 4
      assert view.chart.spans |> length() == 4
    end
  end

  describe "chart payload integration" do
    test "result_for_attempt includes expected tone targets and reference contour" do
      user = user_fixture()

      entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          hsk_level: 1
        })

      contour = %{"points" => [[0, 0.0], [300, 1.5]]}

      assert {:ok, _contour} =
               Practice.upsert_reference_contour(%{
                 target_kind: "word",
                 target_key: "dictionary_entry:#{entry.id}",
                 text: "你好",
                 contour: contour
               })

      assert {:ok, attempt} = Practice.start_attempt(user.id, "word", entry)
      assert {:ok, _finished} = finish_nihao(attempt)

      fetched = Practice.get_attempt(user.id, attempt.id)
      view = Practice.result_for_attempt(fetched)

      assert view.chart.reference == contour
      assert Map.has_key?(view.chart.expected, 0)
      assert Map.has_key?(view.chart.expected, 1)
      assert view.chart.y_range == [-8.0, 8.0]
      assert view.chart.tone_colors == true
      assert Enum.map(view.chart.spans, &{&1.index, &1.approximate?}) == [{0, false}, {1, false}]

      view_without_colors = Practice.result_for_attempt(fetched, tone_colors: false)
      assert view_without_colors.chart.tone_colors == false
    end
  end

  describe "ops, deletion and logging" do
    test "deleting a user cascades practice attempts and syllable results" do
      user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})

      assert {:ok, attempt} = Practice.start_attempt(user.id, "word", entry)
      assert {:ok, finished} = finish_nihao(attempt)

      assert Repo.aggregate(from(a in Attempt, where: a.user_id == ^user.id), :count) == 1

      assert Repo.aggregate(
               from(s in SyllableResult, where: s.attempt_id == ^finished.id),
               :count
             ) == 2

      Repo.delete!(user)

      assert Repo.aggregate(from(a in Attempt, where: a.id == ^attempt.id), :count) == 0

      assert Repo.aggregate(
               from(s in SyllableResult, where: s.attempt_id == ^finished.id),
               :count
             ) == 0
    end

    test "provider failure logs warn/error with attempt/request ids and emits error telemetry without key/audio" do
      start_supervised!(Assessment.Fake)
      Assessment.Fake.reset()

      Assessment.Fake.set(
        assess: [
          {:error,
           {:toneperfect, :insufficient_credits,
            %{
              status: 402,
              code: "insufficient_credits",
              message: "Insufficient credits",
              request_id: "req_402"
            }}}
        ]
      )

      handler_id = "practice-error-log-#{System.unique_integer([:positive])}"
      parent = self()

      :ok =
        :telemetry.attach(
          handler_id,
          [:language_app, :practice, :assess],
          fn event, measurements, metadata, _config ->
            send(parent, {:telemetry, event, measurements, metadata})
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})

      log =
        capture_log(fn ->
          assert {:error, {:toneperfect, :insufficient_credits, %{request_id: "req_402"}}} =
                   Practice.assess_word(
                     user,
                     entry,
                     "secret-audio-bytes",
                     "nihao.webm",
                     "audio/webm"
                   )
        end)

      assert log =~ "practice assessment error"
      assert log =~ "reason=:insufficient_credits"
      assert log =~ "status=402"
      assert log =~ "attempt_id="
      assert log =~ "req_402"
      refute log =~ "secret-audio-bytes"
      refute log =~ "tp_test"
      refute log =~ "Insufficient credits"

      assert_receive {:telemetry, [:language_app, :practice, :assess], measurements, metadata}
      assert measurements.status == "error"
      assert measurements.credits == 0
      [_, attempt_id_text] = Regex.run(~r/attempt_id=(\d+)/, log)
      assert metadata.attempt_id == String.to_integer(attempt_id_text)
      assert metadata.provider == "toneperfect"
      assert metadata.kind == "word"
      refute inspect({measurements, metadata}) =~ "secret-audio-bytes"
    end

    test "passes dev/test TONEPERFECT_TEST_OUTCOME through to the adapter" do
      user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})
      parent = self()

      plug = fn conn ->
        headers = Map.new(conn.req_headers)
        send(parent, {:test_outcome, headers["toneperfect-test-outcome"]})

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(
          200,
          Jason.encode!(%{"assessable" => false, "reason" => "no_speech"})
        )
      end

      old_env = System.get_env("TONEPERFECT_TEST_OUTCOME")
      System.put_env("TONEPERFECT_TEST_OUTCOME", "insufficient_credits")

      on_exit(fn ->
        if old_env,
          do: System.put_env("TONEPERFECT_TEST_OUTCOME", old_env),
          else: System.delete_env("TONEPERFECT_TEST_OUTCOME")
      end)

      assert {:ok, _payload} =
               Practice.assess_word(user, entry, "audio", "a.webm", "audio/webm",
                 adapter: LanguageApp.Practice.Assessment.TonePerfect,
                 api_key: "tp_test_key_123",
                 base_url: "https://api.toneperfect.test",
                 req_options: [plug: plug]
               )

      assert_receive {:test_outcome, "insufficient_credits"}
    end
  end

  describe "live-validation tuning" do
    test "omits pinyin override when numeric syllables do not match Hanzi count (erhua)" do
      start_supervised!(Assessment.Fake)
      Assessment.Fake.reset()
      user = user_fixture()

      erhua =
        dictionary_entry_fixture(%{simplified: "一点儿", pinyin: "yīdiǎnr", hsk_level: 1})

      assert {:ok, _} =
               Practice.assess_word(user, erhua, "audio", "a.webm", "audio/webm",
                 adapter: Assessment.Fake
               )

      [call] = Assessment.Fake.calls()
      refute Keyword.has_key?(call.opts, :pinyin)

      Assessment.Fake.set(assess: [Assessment.Fake.fixture(:bushi)])
      regular = dictionary_entry_fixture(%{simplified: "不是", pinyin: "bùshì", hsk_level: 1})

      assert {:ok, _} =
               Practice.assess_word(user, regular, "audio", "a.webm", "audio/webm",
                 adapter: Assessment.Fake
               )

      [call2] = Assessment.Fake.calls()
      assert call2.opts[:pinyin] == "bu4 shi4"
    end

    test "sentence assessment uses content citation tones and punctuation phrase breaks" do
      start_supervised!(Assessment.Fake)
      Assessment.Fake.reset()
      user = user_fixture()

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好，我们一起学习吧。",
          pinyin: "nǐ hǎo, wǒmen yīqǐ xuéxí ba.",
          en_text: "Hi, let's study together."
        })

      hanzi = ["你", "好", "我", "们", "一", "起", "学", "习", "吧"]
      pinyins = ["ni3", "hao3", "wo3", "men5", "yi1", "qi3", "xue2", "xi2", "ba5"]
      tones = [3, 3, 3, 5, 1, 3, 2, 2, 5]

      syllables =
        Enum.zip([hanzi, pinyins, tones])
        |> Enum.with_index()
        |> Enum.map(fn {{hanzi, pinyin, tone}, index} ->
          %{
            index: index,
            hanzi: hanzi,
            pinyin: pinyin,
            score: 95,
            decision: "no_correction",
            start_ms: index * 200,
            end_ms: index * 200 + 180,
            initial: %{expected: nil, heard: nil, score: nil, decision: "no_correction"},
            final: %{expected: nil, heard: nil, score: nil, decision: "no_correction"},
            tone: %{
              expected: tone,
              heard: tone,
              score: 95,
              decision: "no_correction",
              confidence: "high",
              alternatives: []
            }
          }
        end)

      normalized = %{
        provider: "toneperfect",
        assessable?: true,
        reason: nil,
        warnings: [],
        scores: %{overall: 95, pronunciation: 95, tone: 95, fluency: 95},
        credits: 1,
        test?: true,
        syllables: syllables,
        raw: %{}
      }

      Assessment.Fake.set(assess: [normalized])

      assert {:ok, payload} =
               Practice.assess_sentence(user, sentence, "audio", "sentence.webm", "audio/webm")

      [you, hao, wo, _men, yi, _qi, _xue, _xi, _ba] = payload.syllables

      # Phrase break at the comma stops the T3 chain: 你好 sandhi applies, 我 stays 3.
      assert you.surface_tone == 2
      assert hao.surface_tone == 3
      assert wo.surface_tone == 3

      # 一 uses content citation tone 1 -> surface 4 (not result-derived 4 as citation).
      assert yi.citation_tone == 1
      assert yi.surface_tone == 4
      assert yi.rule_fired == "yi_before_non_t4"

      assert "Third-tone sandhi: nǐ hǎo → ní hǎo" in payload.sandhi_notes
      assert "一 sandhi: yī qǐ → yì qǐ" in payload.sandhi_notes
      refute Enum.any?(payload.sandhi_notes, &(&1 =~ "wǒ"))
    end

    test "PRACTICE_ENABLED=false rollback flag disables assessment even with Fake/key" do
      original = Application.get_env(:language_app, :practice_enabled)
      on_exit(fn -> Application.put_env(:language_app, :practice_enabled, original) end)

      Application.put_env(:language_app, :practice_enabled, false)
      refute Practice.assessment_enabled?()

      Application.put_env(:language_app, :practice_enabled, true)
      assert Practice.assessment_enabled?()
    end
  end

  describe "audio and availability" do
    test "resolve_item_audio signs sentence audio and word contour audio" do
      story = story_with_content_fixture(%{hsk_level: 1})
      sentence = story.chapters |> hd() |> Map.get(:sentences) |> hd()
      {:ok, sentence} = Library.update_sentence(sentence, %{audio_url: "audio/lesson/test.mp3"})

      url = Practice.resolve_item_audio("sentence", sentence)
      assert is_binary(url)
      assert URI.parse(url).path == "/uploads/audio/lesson/test.mp3"

      no_audio_story = story_with_content_fixture(%{hsk_level: 1})
      no_audio_sentence = no_audio_story.chapters |> hd() |> Map.get(:sentences) |> hd()
      assert Practice.resolve_item_audio("sentence", no_audio_sentence) == nil

      assert Practice.resolve_item_audio("sentence", 999_999) == nil

      word = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})

      assert Practice.resolve_item_audio("word", word) == nil

      assert {:ok, _contour} =
               Practice.upsert_reference_contour(%{
                 target_kind: "word",
                 target_key: "dictionary_entry:#{word.id}",
                 text: "你好",
                 audio_storage_key: "audio/words/nihao.mp3"
               })

      word_url = Practice.resolve_item_audio("word", word)
      assert URI.parse(word_url).path == "/uploads/audio/words/nihao.mp3"

      assert Practice.resolve_item_audio("word", 999_999) == nil
      assert Practice.resolve_item_audio("invalid", word) == nil
      assert Practice.resolve_item_audio("word", %{id: nil}) == nil
    end

    test "assessment_enabled? is true for Fake and when a key is configured" do
      assert Practice.assessment_enabled?()

      original = Application.get_env(:language_app, Assessment)
      original_env = System.get_env("TONEPERFECT_API_KEY")

      on_exit(fn ->
        Application.put_env(:language_app, Assessment, original)

        if original_env do
          System.put_env("TONEPERFECT_API_KEY", original_env)
        else
          System.delete_env("TONEPERFECT_API_KEY")
        end
      end)

      Application.put_env(
        :language_app,
        Assessment,
        Keyword.merge(original, adapter: TonePerfect, api_key: nil)
      )

      System.delete_env("TONEPERFECT_API_KEY")
      refute Practice.assessment_enabled?()

      Application.put_env(
        :language_app,
        Assessment,
        Keyword.merge(original, adapter: TonePerfect, api_key: "tp_test_abc")
      )

      assert Practice.assessment_enabled?()
    end
  end
end
