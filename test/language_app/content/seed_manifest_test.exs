defmodule LanguageApp.Content.SeedManifestTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{SeedManifest}
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Vocabulary

  setup do
    ContentFixtures.insert_test_dictionary!()
    :ok
  end

  test "restore! resolves dictionary entries per record language without top-level language",
       %{} do
    ru_entry =
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "мама",
        pinyin: "ма́ма",
        definitions: ["mother"],
        hsk_level: 1
      })

    ru_story =
      sample_record()
      |> Map.put("language", "ru")
      |> Map.put("title_zh", "Моя семья")
      |> Map.put("cover_image_url", nil)
      |> put_in(
        ["chapters", Access.at(0), "sentences", Access.at(0), "tokens"],
        [
          %{
            "position" => 0,
            "surface" => "мама",
            "pinyin" => "ма́ма",
            "hsk_level" => 1,
            "char_start" => 0,
            "char_end" => 4,
            "dictionary_simplified" => "мама",
            "dictionary_pinyin" => "ма́ма"
          }
        ]
      )

    stats = SeedManifest.restore!(%{"stories" => [ru_story]})
    assert stats.stories == 1

    story = Repo.get_by!(Story, title_zh: "Моя семья")
    assert story.language_code == "ru"

    [chapter] = Library.get_story_with_content(story.id).chapters
    [sentence] = chapter.sentences
    [token] = sentence.tokens
    assert token.dictionary_entry_id == ru_entry.id
  end

  test "coverless title fallback does not claim a differently-covered story", %{} do
    covered =
      sample_record()
      |> Map.put("slug", "covered")
      |> Map.put("title_zh", "Мой день")
      |> Map.put("cover_image_url", "seed/covers/covered.svg")

    SeedManifest.restore_missing!(%{"stories" => [covered]})
    existing = Repo.get_by!(Story, cover_image_url: "seed/covers/covered.svg")

    coverless =
      sample_record()
      |> Map.put("slug", "coverless")
      |> Map.put("title_zh", "Мой день")
      |> Map.put("cover_image_url", nil)

    stats = SeedManifest.restore_missing!(%{"stories" => [coverless, covered]})
    assert stats.stories == 1
    assert stats.skipped == 1
    assert Repo.aggregate(Story, :count) == 2
    assert Repo.get!(Story, existing.id).cover_image_url == "seed/covers/covered.svg"

    assert Repo.one!(
             from s in Story,
               where: s.title_zh == "Мой день" and is_nil(s.cover_image_url)
           )
  end

  test "restore! falls back from blank legacy fields to text/reading/translation aliases", %{} do
    sentence =
      sample_record()
      |> get_in(["chapters", Access.at(0), "sentences", Access.at(0)])
      |> Map.put("zh_text", "")
      |> Map.put("text", "今天。")
      |> Map.put("pinyin", "")
      |> Map.put("reading", "Jīntiān.")
      |> Map.put("en_text", "")
      |> Map.put("translation", "Today.")
      |> Map.put("tokens", [
        %{
          "position" => 0,
          "surface" => "今天",
          "pinyin" => "",
          "reading" => "jīntiān",
          "hsk_level" => 1,
          "char_start" => 0,
          "char_end" => 2,
          "dictionary_simplified" => "今天",
          "dictionary_pinyin" => "jīntiān"
        }
      ])

    chapter =
      sample_record()
      |> get_in(["chapters", Access.at(0)])
      |> Map.put("title_zh", "")
      |> Map.put("title_target", "第一章")
      |> Map.put("sentences", [sentence])

    record =
      sample_record()
      |> Map.put("chapters", [chapter])

    SeedManifest.restore!(%{"stories" => [record]})
    story = Repo.get_by!(Story, title_zh: "今天的故事")
    full = Library.get_story_with_content(story.id)
    restored_chapter = hd(full.chapters)
    restored_sentence = hd(restored_chapter.sentences)
    restored_token = hd(restored_sentence.tokens)

    assert restored_chapter.title_zh == "第一章"
    assert restored_sentence.zh_text == "今天。"
    assert restored_sentence.pinyin == "Jīntiān."
    assert restored_sentence.en_text == "Today."
    assert restored_token.pinyin == "jīntiān"
  end

  defp sample_record do
    %{
      "slug" => "manifest-test",
      "hsk_level" => 1,
      "title_zh" => "今天的故事",
      "title_en" => "Today's Story",
      "description" => "A tiny manifest test story.",
      "cover_image_url" => "seed/covers/manifest-test.svg",
      "status" => "published",
      "source" => "seed",
      "verification_status" => "passed",
      "verification_notes" => "AI verifier passed (score 95).",
      "verified_at" => "2026-12-17T00:00:00Z",
      "published_at" => "2026-12-17T00:00:01Z",
      "cast" => %{
        "characters" => ["妈妈"],
        "voices" => %{
          "narrator" => "zh-CN-XiaoxiaoNeural",
          "妈妈" => "zh-CN-XiaoyiNeural"
        }
      },
      "chapters" => [
        %{
          "position" => 0,
          "title_zh" => "第一章",
          "title_en" => "Chapter One",
          "audio_url" => "seed/audio/manifest-test/chapter-1.mp3",
          "audio_duration_ms" => 1200,
          "sentences" => [
            %{
              "position" => 0,
              "zh_text" => "今天。",
              "pinyin" => "Jīntiān.",
              "en_text" => "Today.",
              "speaker" => "妈妈",
              "audio_url" => "seed/audio/manifest-test/chapter-1/sentence-1.mp3",
              "english_audio_url" => "seed/audio/manifest-test/chapter-1/sentence-1-en.mp3",
              "audio_start_ms" => 0,
              "audio_end_ms" => 1200,
              "tokens" => [
                %{
                  "position" => 0,
                  "surface" => "今天",
                  "pinyin" => "jīntiān",
                  "hsk_level" => 1,
                  "char_start" => 0,
                  "char_end" => 2,
                  "start_ms" => 50,
                  "end_ms" => 950,
                  "dictionary_simplified" => "今天",
                  "dictionary_pinyin" => "jīntiān"
                }
              ]
            }
          ]
        }
      ]
    }
  end

  defp sample_manifest do
    SeedManifest.empty(%{"stories" => [sample_record()]})
  end

  defp second_record do
    sample_record()
    |> Map.put("slug", "manifest-test-2")
    |> Map.put("title_zh", "明天的故事")
    |> Map.put("title_en", "Tomorrow's Story")
    |> Map.put("cover_image_url", "seed/covers/manifest-test-2.svg")
    |> Map.put("chapters", [
      %{
        "position" => 0,
        "title_zh" => "第二章",
        "title_en" => "Chapter Two",
        "audio_url" => "seed/audio/manifest-test-2/chapter-1.mp3",
        "audio_duration_ms" => 900,
        "sentences" => [
          %{
            "position" => 0,
            "zh_text" => "今天。",
            "pinyin" => "Jīntiān.",
            "en_text" => "Today.",
            "audio_url" => "seed/audio/manifest-test-2/chapter-1/sentence-1.mp3",
            "audio_start_ms" => 0,
            "audio_end_ms" => 900,
            "tokens" => [
              %{
                "position" => 0,
                "surface" => "今天",
                "pinyin" => "jīntiān",
                "hsk_level" => 1,
                "char_start" => 0,
                "char_end" => 2,
                "start_ms" => 40,
                "end_ms" => 800,
                "dictionary_simplified" => "今天",
                "dictionary_pinyin" => "jīntiān"
              }
            ]
          }
        ]
      }
    ])
  end

  defp content_ids(story_id) do
    full = Library.get_story_with_content(story_id)

    %{
      story_id: full.id,
      chapter_ids: Enum.map(full.chapters, & &1.id),
      sentence_ids:
        Enum.map(full.chapters, fn chapter -> Enum.map(chapter.sentences, & &1.id) end),
      token_ids:
        Enum.map(full.chapters, fn chapter ->
          Enum.map(chapter.sentences, fn sentence -> Enum.map(sentence.tokens, & &1.id) end)
        end)
    }
  end

  test "saves and loads a manifest with metadata while preserving story order" do
    dir = Path.join(System.tmp_dir!(), "seed_manifest_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "stories.json")
    on_exit(fn -> File.rm_rf(dir) end)

    second =
      sample_record()
      |> Map.put("slug", "hsk2-story")
      |> Map.put("hsk_level", 2)
      |> Map.put("cover_image_url", "seed/covers/hsk2-story.svg")

    # Order is part of the mobile content-ID contract: saving must not sort by
    # level/slug (that would renumber existing stories and sentences).
    manifest = SeedManifest.empty(%{"stories" => [second, sample_record()]})
    assert :ok = SeedManifest.save!(manifest, path)

    assert {:ok, loaded} = SeedManifest.load(path)
    assert loaded["schema_version"] == 1
    assert loaded["story_count"] == 2
    assert loaded["stories_by_level"] == %{"1" => 1, "2" => 1}
    assert loaded["attribution"] =~ "CC-CEDICT"
    assert Enum.map(loaded["stories"], & &1["slug"]) == ["hsk2-story", "manifest-test"]

    # Round-trip preserves nested content and timings.
    story = Enum.find(loaded["stories"], &(&1["slug"] == "manifest-test"))
    assert story["title_zh"] == "今天的故事"

    assert get_in(story, [
             "chapters",
             Access.at(0),
             "sentences",
             Access.at(0),
             "tokens",
             Access.at(0),
             "start_ms"
           ]) == 50

    assert get_in(story, [
             "chapters",
             Access.at(0),
             "sentences",
             Access.at(0),
             "english_audio_url"
           ]) == "seed/audio/manifest-test/chapter-1/sentence-1-en.mp3"
  end

  test "upsert_story replaces in place and appends new stories at the end" do
    first = sample_record()
    second = second_record()
    updated = Map.put(first, "title_zh", "更新的故事")

    replaced =
      SeedManifest.upsert_story([first, second], updated, match: ["slug"])

    assert Enum.map(replaced, & &1["slug"]) == ["manifest-test", "manifest-test-2"]
    assert hd(replaced)["title_zh"] == "更新的故事"

    # Legacy manifests may store numeric fields as strings; matching must
    # still treat "1" and 1 as the same story rather than appending a duplicate.
    string_level_first = Map.put(first, "hsk_level", "1")

    matched =
      SeedManifest.upsert_story([string_level_first, second], updated,
        match: [
          "slug",
          "hsk_level"
        ]
      )

    assert Enum.map(matched, & &1["slug"]) == ["manifest-test", "manifest-test-2"]
    assert hd(matched)["title_zh"] == "更新的故事"

    appended = SeedManifest.upsert_story([first], second, match: ["slug", "hsk_level"])

    assert Enum.map(appended, & &1["slug"]) == ["manifest-test", "manifest-test-2"]
    assert List.last(appended)["title_zh"] == "明天的故事"

    # Duplicate existing matches collapse into the replaced position.
    deduped = SeedManifest.upsert_story([first, second, first], updated, match: ["slug"])
    assert Enum.map(deduped, & &1["slug"]) == ["manifest-test", "manifest-test-2"]

    assert_raise ArgumentError, fn ->
      SeedManifest.upsert_story([first], updated, match: [])
    end
  end

  test "restore! recreates stories/chapters/sentences/tokens and links dictionary entries" do
    stats = SeedManifest.restore!(sample_manifest())
    assert stats == %{stories: 1, chapters: 1, sentences: 1, tokens: 1}

    story = Repo.get_by!(Library.Story, title_zh: "今天的故事")
    assert story.status == "published"
    assert story.source == "seed"
    assert story.verification_status == "passed"
    assert %DateTime{} = story.verified_at
    assert %DateTime{} = story.published_at
    assert story.cover_image_url == "seed/covers/manifest-test.svg"

    assert story.cast == %{
             "characters" => ["妈妈"],
             "voices" => %{
               "narrator" => "zh-CN-XiaoxiaoNeural",
               "妈妈" => "zh-CN-XiaoyiNeural"
             }
           }

    full = Library.get_story_with_content(story.id)
    assert [chapter] = full.chapters
    assert chapter.audio_url == "seed/audio/manifest-test/chapter-1.mp3"
    assert chapter.audio_duration_ms == 1200

    assert [sentence] = chapter.sentences
    assert sentence.zh_text == "今天。"
    assert sentence.speaker == "妈妈"
    assert sentence.audio_url == "seed/audio/manifest-test/chapter-1/sentence-1.mp3"
    assert sentence.english_audio_url == "seed/audio/manifest-test/chapter-1/sentence-1-en.mp3"
    assert sentence.audio_start_ms == 0
    assert sentence.audio_end_ms == 1200

    assert [token] = sentence.tokens
    entry = Vocabulary.get_dictionary_entry_by_simplified("今天", "jīntiān")
    assert entry != nil
    assert token.dictionary_entry_id == entry.id
    assert token.surface == "今天"
    assert token.char_start == 0 and token.char_end == 2
    assert token.start_ms == 50 and token.end_ms == 950
  end

  test "restore! computes sentence HSK levels from tokens and falls back to story level" do
    advanced_token = %{
      "position" => 0,
      "surface" => "今天",
      "pinyin" => "jīntiān",
      "hsk_level" => 5,
      "char_start" => 0,
      "char_end" => 2,
      "start_ms" => 50,
      "end_ms" => 950,
      "dictionary_simplified" => "今天",
      "dictionary_pinyin" => "jīntiān"
    }

    second_sentence = %{
      "position" => 1,
      "zh_text" => "明天。",
      "pinyin" => "Míngtiān.",
      "en_text" => "Tomorrow.",
      "speaker" => "narrator",
      "tokens" => []
    }

    record =
      update_in(sample_record(), ["chapters", Access.at(0), "sentences"], fn [sentence] ->
        [
          Map.put(sentence, "tokens", [advanced_token]),
          second_sentence
        ]
      end)

    manifest = SeedManifest.empty(%{"stories" => [record]})
    SeedManifest.restore!(manifest)

    story = Repo.get_by!(Story, title_zh: "今天的故事")

    sentences =
      story.id
      |> Library.get_story_with_content()
      |> Map.get(:chapters)
      |> hd()
      |> Map.get(:sentences)

    sentences = Enum.sort_by(sentences, & &1.position)

    assert Enum.at(sentences, 0).hsk_level == 5
    assert Enum.at(sentences, 1).hsk_level == 1
  end

  test "restore! and restore_missing! apply manifest word audio to dictionary entries" do
    record =
      sample_record()
      |> Map.put("word_audio", [
        %{
          "simplified" => "今天",
          "pinyin" => "jīntiān",
          "audio_url" => "seed/audio/words/today.mp3"
        }
      ])

    manifest = SeedManifest.empty(%{"stories" => [record]})
    SeedManifest.restore!(manifest)

    entry = Vocabulary.get_dictionary_entry_by_simplified("今天", "jīntiān")
    assert entry.audio_url == "seed/audio/words/today.mp3"

    # Existing stories are skipped by restore_missing!, but dictionary word
    # audio links are still refreshed from the manifest.
    updated_record =
      Map.put(record, "word_audio", [
        %{
          "simplified" => "今天",
          "pinyin" => "jīntiān",
          "audio_url" => "seed/audio/words/today-v2.mp3"
        }
      ])

    stats = SeedManifest.restore_missing!(SeedManifest.empty(%{"stories" => [updated_record]}))
    assert stats.skipped == 1
    assert stats.stories == 0
    assert Vocabulary.get_dictionary_entry(entry.id).audio_url == "seed/audio/words/today-v2.mp3"
  end

  test "restore! is idempotent (keeps a single story and rebuilds children)" do
    manifest = sample_manifest()
    SeedManifest.restore!(manifest)
    story_id = Repo.get_by!(Library.Story, title_zh: "今天的故事").id

    stats = SeedManifest.restore!(manifest)
    assert stats == %{stories: 1, chapters: 1, sentences: 1, tokens: 1}

    assert Repo.aggregate(Story, :count) == 1
    assert Repo.aggregate(Chapter, :count) == 1
    assert Repo.aggregate(Sentence, :count) == 1
    assert Repo.aggregate(Token, :count) == 1
    assert Repo.get_by!(Library.Story, title_zh: "今天的故事").id == story_id
  end

  test "restore! rolls back the story and its children when a later token fails" do
    manifest = sample_manifest()
    SeedManifest.restore!(manifest)
    story = Repo.get_by!(Story, title_zh: "今天的故事")

    broken =
      manifest
      |> put_in(["stories", Access.at(0), "title_zh"], "被破坏的故事")
      |> put_in(
        [
          "stories",
          Access.at(0),
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0),
          "dictionary_simplified"
        ],
        "不存在"
      )
      |> put_in(
        [
          "stories",
          Access.at(0),
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0),
          "dictionary_pinyin"
        ],
        "bù cún zài"
      )

    error = assert_raise RuntimeError, fn -> SeedManifest.restore!(broken) end
    assert error.message =~ "dictionary entry not found"

    # The existing published story and all of its content are intact.
    assert Repo.aggregate(Story, :count) == 1
    assert Repo.aggregate(Chapter, :count) == 1
    assert Repo.aggregate(Sentence, :count) == 1
    assert Repo.aggregate(Token, :count) == 1

    reloaded = Repo.get_by!(Story, id: story.id)
    assert reloaded.title_zh == "今天的故事"
    assert reloaded.status == "published"
    assert reloaded.cover_image_url == "seed/covers/manifest-test.svg"

    full = Library.get_story_with_content(story.id)
    assert [chapter] = full.chapters
    assert [sentence] = chapter.sentences
    assert [token] = sentence.tokens
    assert token.surface == "今天"
  end

  describe "restore_missing!/2" do
    test "restores only missing stories and preserves existing content and user progress" do
      manifest_one = sample_manifest()

      assert %{stories: 1, chapters: 1, sentences: 1, tokens: 1, skipped: 0, existing: 0} =
               SeedManifest.restore_missing!(manifest_one)

      existing = Repo.get_by!(Story, title_zh: "今天的故事")
      before_ids = content_ids(existing.id)
      [chapter] = Library.get_story_with_content(existing.id).chapters
      [sentence] = chapter.sentences

      user = user_fixture()

      {:ok, progress} =
        Library.update_user_story_progress(user.id, existing.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 42.5
        })

      existing_updated_at = Repo.get!(Story, existing.id).updated_at

      manifest_two =
        SeedManifest.empty(%{"stories" => [sample_record(), second_record()]})

      stats = SeedManifest.restore_missing!(manifest_two)

      assert %{stories: 1, chapters: 1, sentences: 1, tokens: 1, skipped: 1, existing: 1} = stats

      # Existing story, chapters, sentences, tokens, user and progress are untouched.
      assert Repo.get_by!(Story, title_zh: "今天的故事").id == existing.id
      assert Repo.get!(Story, existing.id).updated_at == existing_updated_at
      assert content_ids(existing.id) == before_ids
      assert Repo.get!(LanguageApp.Accounts.User, user.id).username == user.username

      reloaded_progress = Library.get_user_story_progress(user.id, existing.id)
      assert reloaded_progress.id == progress.id
      assert reloaded_progress.chapter_id == chapter.id
      assert reloaded_progress.sentence_id == sentence.id
      assert reloaded_progress.percent_complete == 42.5

      # The new manifest story is restored as a separate published row with a new id.
      new_story = Repo.get_by!(Story, title_zh: "明天的故事")
      assert new_story.id != existing.id
      assert new_story.source == "seed"
      assert new_story.status == "published"
      assert new_story.cover_image_url == "seed/covers/manifest-test-2.svg"
      assert Repo.aggregate(Story, :count) == 2

      new_ids = content_ids(new_story.id)

      # Running again is idempotent: both stories are skipped and no rows change.
      stats_again = SeedManifest.restore_missing!(manifest_two)

      assert %{stories: 0, chapters: 0, sentences: 0, tokens: 0, skipped: 2, existing: 2} =
               stats_again

      assert Repo.aggregate(Story, :count) == 2
      assert content_ids(existing.id) == before_ids
      assert content_ids(new_story.id) == new_ids
      assert Library.get_user_story_progress(user.id, existing.id).percent_complete == 42.5
    end

    test "does not claim a covered story by title fallback when cover keys differ" do
      manifest_one = sample_manifest()
      SeedManifest.restore_missing!(manifest_one)
      existing = Repo.get_by!(Story, title_zh: "今天的故事")

      renamed_cover =
        update_in(sample_manifest(), ["stories", Access.at(0), "cover_image_url"], fn _ ->
          "seed/covers/renamed-cover.svg"
        end)

      assert %{stories: 1, skipped: 0, existing: 0} =
               SeedManifest.restore_missing!(renamed_cover)

      assert Repo.aggregate(Story, :count) == 2
      assert Repo.get!(Story, existing.id).cover_image_url == "seed/covers/manifest-test.svg"

      renamed =
        Repo.get_by!(Story, cover_image_url: "seed/covers/renamed-cover.svg")

      assert renamed.title_zh == "今天的故事"
    end

    test "rolls back a failing new story without touching existing content or progress" do
      SeedManifest.restore_missing!(sample_manifest())
      existing = Repo.get_by!(Story, title_zh: "今天的故事")
      before_ids = content_ids(existing.id)
      [chapter] = Library.get_story_with_content(existing.id).chapters
      [sentence] = chapter.sentences
      user = user_fixture()

      {:ok, progress} =
        Library.update_user_story_progress(user.id, existing.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 12.0
        })

      broken =
        second_record()
        |> put_in(
          [
            "chapters",
            Access.at(0),
            "sentences",
            Access.at(0),
            "tokens",
            Access.at(0),
            "dictionary_simplified"
          ],
          "不存在"
        )
        |> put_in(
          [
            "chapters",
            Access.at(0),
            "sentences",
            Access.at(0),
            "tokens",
            Access.at(0),
            "dictionary_pinyin"
          ],
          "bù cún zài"
        )

      manifest = SeedManifest.empty(%{"stories" => [sample_record(), broken]})

      error = assert_raise RuntimeError, fn -> SeedManifest.restore_missing!(manifest) end
      assert error.message =~ "dictionary entry not found"

      assert Repo.aggregate(Story, :count) == 1
      assert Repo.aggregate(Chapter, :count) == 1
      assert Repo.aggregate(Sentence, :count) == 1
      assert Repo.aggregate(Token, :count) == 1
      assert content_ids(existing.id) == before_ids
      refute Repo.get_by(Story, title_zh: "明天的故事")

      reloaded_progress = Library.get_user_story_progress(user.id, existing.id)
      assert reloaded_progress.id == progress.id
      assert reloaded_progress.percent_complete == 12.0
    end
  end

  test "restore! resets ContentIds cache when a later story fails after an earlier commit" do
    _ = ContentIds.manifest_stories()

    broken =
      second_record()
      |> put_in(
        [
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0),
          "dictionary_simplified"
        ],
        "不存在"
      )
      |> put_in(
        [
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0),
          "dictionary_pinyin"
        ],
        "bù cún zài"
      )

    mapped_record =
      sample_record()
      |> Map.merge(%{
        "slug" => "authored-hsk1-01",
        "title_zh" => "你好！",
        "title_en" => "Hello!",
        "cover_image_url" => "seed/covers/authored-hsk1-01.svg"
      })

    manifest = SeedManifest.empty(%{"stories" => [mapped_record, broken]})

    error = assert_raise RuntimeError, fn -> SeedManifest.restore!(manifest) end
    assert error.message =~ "dictionary entry not found"

    story = Repo.get_by!(Story, title_zh: "你好！")
    [chapter] = Library.get_story_with_content(story.id).chapters
    [sentence] = chapter.sentences

    assert ContentIds.seed_story_mobile_id(story) == 1
    assert ContentIds.seed_chapter_mobile_id(chapter) == 101
    assert ContentIds.seed_sentence_mobile_id(sentence) == 101_001
    assert {:ok, %{id: sentence_id}} = ContentIds.mobile_sentence_to_db_sentence(101_001)
    assert sentence_id == sentence.id
  end

  test "restore_missing! resets ContentIds cache when a later story fails after an earlier commit" do
    _ = ContentIds.manifest_stories()

    broken =
      second_record()
      |> put_in(
        [
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0),
          "dictionary_simplified"
        ],
        "不存在"
      )
      |> put_in(
        [
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0),
          "dictionary_pinyin"
        ],
        "bù cún zài"
      )

    mapped_record =
      sample_record()
      |> Map.merge(%{
        "slug" => "authored-hsk1-01",
        "title_zh" => "你好！",
        "title_en" => "Hello!",
        "cover_image_url" => "seed/covers/authored-hsk1-01.svg"
      })

    manifest = SeedManifest.empty(%{"stories" => [mapped_record, broken]})

    error = assert_raise RuntimeError, fn -> SeedManifest.restore_missing!(manifest) end
    assert error.message =~ "dictionary entry not found"

    story = Repo.get_by!(Story, title_zh: "你好！")
    [chapter] = Library.get_story_with_content(story.id).chapters
    [sentence] = chapter.sentences

    assert ContentIds.seed_story_mobile_id(story) == 1
    assert ContentIds.seed_chapter_mobile_id(chapter) == 101
    assert ContentIds.seed_sentence_mobile_id(sentence) == 101_001
  end

  test "restore! raises clearly when a token's dictionary entry is missing" do
    manifest =
      update_in(
        sample_manifest(),
        [
          "stories",
          Access.at(0),
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0)
        ],
        fn token ->
          %{token | "dictionary_simplified" => "不存在", "dictionary_pinyin" => "bù cún zài"}
        end
      )

    error = assert_raise RuntimeError, fn -> SeedManifest.restore!(manifest) end
    assert error.message =~ "dictionary entry not found"
    assert error.message =~ "mix content.import_hsk"
  end
end
