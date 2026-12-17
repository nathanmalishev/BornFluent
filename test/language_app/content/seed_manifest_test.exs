defmodule LanguageApp.Content.SeedManifestTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{SeedManifest}
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.Vocabulary

  setup do
    ContentFixtures.insert_test_dictionary!()
    :ok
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
              "audio_url" => "seed/audio/manifest-test/chapter-1/sentence-1.mp3",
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

  test "saves and loads a manifest with metadata and sorted stories" do
    dir = Path.join(System.tmp_dir!(), "seed_manifest_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "stories.json")
    on_exit(fn -> File.rm_rf(dir) end)

    second =
      sample_record()
      |> Map.put("slug", "hsk2-story")
      |> Map.put("hsk_level", 2)
      |> Map.put("cover_image_url", "seed/covers/hsk2-story.svg")

    manifest = SeedManifest.empty(%{"stories" => [second, sample_record()]})
    assert :ok = SeedManifest.save!(manifest, path)

    assert {:ok, loaded} = SeedManifest.load(path)
    assert loaded["schema_version"] == 1
    assert loaded["story_count"] == 2
    assert loaded["stories_by_level"] == %{"1" => 1, "2" => 1}
    assert loaded["attribution"] =~ "CC-CEDICT"
    assert Enum.map(loaded["stories"], & &1["slug"]) == ["manifest-test", "hsk2-story"]

    # Round-trip preserves nested content and timings.
    story = hd(loaded["stories"])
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

    full = Library.get_story_with_content(story.id)
    assert [chapter] = full.chapters
    assert chapter.audio_url == "seed/audio/manifest-test/chapter-1.mp3"
    assert chapter.audio_duration_ms == 1200

    assert [sentence] = chapter.sentences
    assert sentence.zh_text == "今天。"
    assert sentence.audio_url == "seed/audio/manifest-test/chapter-1/sentence-1.mp3"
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
