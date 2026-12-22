defmodule LanguageApp.LibraryTest do
  use LanguageApp.DataCase

  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, Story, Token, UserStoryProgress}

  describe "create_story/1 and story changeset" do
    test "creates a draft story with defaults" do
      assert {:ok, %Story{} = story} =
               Library.create_story(%{title_zh: "你好", title_en: "Hello", hsk_level: 1})

      assert story.status == "draft"
      assert story.source == "seed"
      assert story.verification_status == "pending"
      assert story.published_at == nil
    end

    test "requires title_zh and hsk_level" do
      assert {:error, changeset} = Library.create_story(%{})
      errors = errors_on(changeset)
      assert "can't be blank" in errors.title_zh
      assert "can't be blank" in errors.hsk_level
    end

    test "validates discrete HSK level 1..9" do
      for bad <- [0, 10, -1] do
        assert {:error, changeset} =
                 Library.create_story(%{title_zh: "测试", hsk_level: bad})

        assert Map.has_key?(errors_on(changeset), :hsk_level)
      end

      for level <- 1..9 do
        assert {:ok, story} =
                 Library.create_story(%{title_zh: "测试", hsk_level: level})

        assert story.hsk_level == level
      end
    end

    test "validates status, source, and verification_status enums on the system changeset" do
      assert {:error, cs} =
               Library.system_create_story(%{title_zh: "x", hsk_level: 1, status: "archived"})

      assert Map.has_key?(errors_on(cs), :status)

      assert {:error, cs} =
               Library.system_create_story(%{title_zh: "x", hsk_level: 1, source: "scraped"})

      assert Map.has_key?(errors_on(cs), :source)

      assert {:error, cs} =
               Library.system_create_story(%{
                 title_zh: "x",
                 hsk_level: 1,
                 verification_status: "maybe"
               })

      assert Map.has_key?(errors_on(cs), :verification_status)
    end

    test "generic create/update cannot mass-assign privileged publishing fields" do
      assert {:ok, story} =
               Library.create_story(%{
                 title_zh: "安全",
                 hsk_level: 1,
                 status: "published",
                 source: "custom",
                 verification_status: "passed",
                 verification_notes: "forged",
                 verified_at: ~U[2026-01-01 00:00:00Z],
                 published_at: ~U[2026-01-01 00:00:00Z]
               })

      assert story.status == "draft"
      assert story.source == "seed"
      assert story.verification_status == "pending"
      assert story.verification_notes == nil
      assert story.verified_at == nil
      assert story.published_at == nil

      assert {:ok, updated} =
               Library.update_story(story, %{
                 title_en: "Updated title",
                 status: "published",
                 verification_status: "passed",
                 verified_at: ~U[2026-01-01 00:00:00Z],
                 published_at: ~U[2026-01-01 00:00:00Z]
               })

      assert updated.title_en == "Updated title"
      assert updated.status == "draft"
      assert updated.verification_status == "pending"
      assert updated.verified_at == nil
      assert updated.published_at == nil
    end

    test "update_story/2 updates content fields only" do
      story = story_fixture()

      assert {:ok, updated} =
               Library.update_story(story, %{
                 title_en: "Updated title",
                 description: "Updated description"
               })

      assert updated.title_en == "Updated title"
      assert updated.description == "Updated description"
      assert updated.verification_status == "pending"
    end

    test "record_verification/2 updates verification metadata only" do
      story = story_fixture()

      assert {:ok, updated} =
               Library.record_verification(story, %{
                 verification_status: "passed",
                 verification_notes: "Looks good",
                 verified_at: ~U[2026-01-01 00:00:00Z],
                 status: "published",
                 published_at: ~U[2026-01-01 00:00:00Z]
               })

      assert updated.verification_status == "passed"
      assert updated.verification_notes == "Looks good"
      assert updated.verified_at == ~U[2026-01-01 00:00:00Z]
      assert updated.status == "draft"
      assert updated.published_at == nil
    end
  end

  describe "publish_story/1" do
    test "publishes a draft and sets published_at" do
      story = story_fixture()

      assert {:ok, %Story{} = published} = Library.publish_story(story)
      assert published.status == "published"
      assert %DateTime{} = published.published_at
    end

    test "accepts a story id and returns :not_found for unknown ids" do
      story = story_fixture()
      assert {:ok, published} = Library.publish_story(story.id)
      assert published.status == "published"
      assert {:error, :not_found} = Library.publish_story(-1)
    end

    test "preserves an existing published_at timestamp" do
      published_at = ~U[2026-01-01 00:00:00Z]
      story = story_fixture(%{status: "published", published_at: published_at})
      assert story.published_at == published_at

      assert {:ok, republished} = Library.publish_story(story)
      assert republished.published_at == published_at
    end
  end

  describe "list_published_stories/1" do
    test "returns only published stories with chapters preloaded in position order" do
      draft = story_fixture(%{title_zh: "草稿", status: "draft"})

      story =
        story_fixture(%{title_zh: "已发布", hsk_level: 2, status: "published"})

      chapter_two = chapter_fixture(story, %{position: 2})
      chapter_one = chapter_fixture(story, %{position: 1})

      stories = Library.list_published_stories()
      assert Enum.map(stories, & &1.id) == [story.id]
      refute Enum.any?(stories, &(&1.id == draft.id))

      [loaded] = stories
      assert Enum.map(loaded.chapters, & &1.id) == [chapter_one.id, chapter_two.id]
    end

    test "filters by discrete HSK level (integer or string)" do
      level_one = story_fixture(%{hsk_level: 1, status: "published"})
      level_two = story_fixture(%{hsk_level: 2, status: "published"})
      draft_level_one = story_fixture(%{hsk_level: 1, status: "draft"})

      assert Enum.map(Library.list_published_stories(1), & &1.id) == [level_one.id]
      assert Enum.map(Library.list_published_stories("1"), & &1.id) == [level_one.id]
      assert Enum.map(Library.list_published_stories(2), & &1.id) == [level_two.id]
      assert Library.list_published_stories(3) == []
      assert Library.list_published_stories("not-a-level") == []
      refute Enum.any?(Library.list_published_stories(1), &(&1.id == draft_level_one.id))
    end

    test "orders by HSK level ascending" do
      level_three = story_fixture(%{hsk_level: 3, status: "published"})
      level_one = story_fixture(%{hsk_level: 1, status: "published"})
      level_two = story_fixture(%{hsk_level: 2, status: "published"})

      assert Enum.map(Library.list_published_stories(), & &1.id) == [
               level_one.id,
               level_two.id,
               level_three.id
             ]
    end

    test "returns an empty list when nothing is published" do
      story_fixture(%{status: "draft"})
      assert Library.list_published_stories() == []
      assert Library.list_published_stories(1) == []
    end
  end

  describe "list_hsk_levels/0" do
    test "returns sorted distinct HSK levels present among published stories" do
      story_fixture(%{hsk_level: 2, status: "published"})
      story_fixture(%{hsk_level: 1, status: "published"})
      story_fixture(%{hsk_level: 2, status: "published"})
      story_fixture(%{hsk_level: 5, status: "draft"})

      assert Library.list_hsk_levels() == [1, 2]
    end

    test "returns an empty list when there are no published stories" do
      assert Library.list_hsk_levels() == []
    end
  end

  describe "get_story/1 and content preloads" do
    test "get_story/1 returns nil for missing ids and get_story!/1 raises" do
      assert Library.get_story(-1) == nil
      assert Library.get_story(nil) == nil
      assert_raise Ecto.NoResultsError, fn -> Library.get_story!(-1) end
    end

    test "get_story_with_content/1 preloads chapters, sentences, tokens, and dictionary entries in order" do
      story = story_fixture(%{title_zh: "有序的故事", status: "published"})

      chapter_two = chapter_fixture(story, %{position: 1, title_en: "Second position name"})
      chapter_one = chapter_fixture(story, %{position: 0, title_en: "First position name"})

      sentence_two =
        sentence_fixture(chapter_one, %{position: 1, zh_text: "第二句。", en_text: "Second."})

      sentence_one =
        sentence_fixture(chapter_one, %{position: 0, zh_text: "第一句。", en_text: "First."})

      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})

      token_two =
        token_fixture(sentence_one, %{
          position: 1,
          surface: "世界",
          char_start: 2,
          char_end: 4,
          start_ms: 400,
          end_ms: 800
        })

      token_one =
        token_fixture(sentence_one, %{
          position: 0,
          surface: "你好",
          dictionary_entry_id: entry.id,
          hsk_level: 1,
          char_start: 0,
          char_end: 2,
          start_ms: 0,
          end_ms: 400
        })

      loaded = Library.get_story_with_content(story.id)

      assert loaded.id == story.id
      assert Enum.map(loaded.chapters, & &1.id) == [chapter_one.id, chapter_two.id]

      [loaded_chapter_one, _] = loaded.chapters
      assert Enum.map(loaded_chapter_one.sentences, & &1.id) == [sentence_one.id, sentence_two.id]

      [loaded_sentence_one, _] = loaded_chapter_one.sentences
      assert Enum.map(loaded_sentence_one.tokens, & &1.id) == [token_one.id, token_two.id]

      [loaded_token_one, loaded_token_two] = loaded_sentence_one.tokens
      assert loaded_token_one.dictionary_entry.id == entry.id
      assert loaded_token_one.dictionary_entry.simplified == "你好"
      assert loaded_token_one.dictionary_entry.hsk_level == 1
      assert loaded_token_two.dictionary_entry == nil
    end

    test "get_story_with_content/1 returns nil for missing ids" do
      assert Library.get_story_with_content(-1) == nil
      assert Library.get_story_with_content(nil) == nil
    end

    test "get_published_story_with_content/1 hides drafts" do
      draft = story_fixture(%{status: "draft"})
      published = story_with_content_fixture()

      assert Library.get_published_story_with_content(draft.id) == nil
      assert Library.get_published_story_with_content(-1) == nil

      loaded = Library.get_published_story_with_content(published.id)
      assert loaded.id == published.id
      assert length(loaded.chapters) == 1
    end
  end

  describe "content schema constraints" do
    setup do
      story = story_fixture()
      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})
      %{story: story, chapter: chapter, sentence: sentence}
    end

    test "chapters are unique per (story_id, position)", %{story: story} do
      assert {:error, changeset} = Library.create_chapter(story.id, %{position: 0})
      assert "has already been taken" in errors_on(changeset).position
    end

    test "chapters require a valid story (foreign key)", %{story: _story} do
      assert {:error, changeset} = Library.create_chapter(-1, %{position: 0})
      assert Map.has_key?(errors_on(changeset), :story_id)
    end

    test "chapters require position and reject negative positions", %{story: story} do
      assert {:error, changeset} = Library.create_chapter(story.id, %{})
      assert "can't be blank" in errors_on(changeset).position

      assert {:error, changeset} = Library.create_chapter(story.id, %{position: -1})
      assert Map.has_key?(errors_on(changeset), :position)
    end

    test "sentences are unique per (chapter_id, position)", %{chapter: chapter} do
      assert {:error, changeset} = Library.create_sentence(chapter.id, %{position: 0})
      assert "has already been taken" in errors_on(changeset).position
    end

    test "sentences validate audio range and FK", %{chapter: chapter} do
      assert {:error, changeset} =
               Library.create_sentence(chapter.id, %{
                 position: 5,
                 audio_start_ms: 500,
                 audio_end_ms: 100
               })

      assert Map.has_key?(errors_on(changeset), :audio_end_ms)

      assert {:error, changeset} =
               Library.create_sentence(-1, %{position: 5})

      assert Map.has_key?(errors_on(changeset), :chapter_id)
    end

    test "tokens are unique per (sentence_id, position)", %{sentence: sentence} do
      token_fixture(sentence, %{position: 0})
      assert {:error, changeset} = Library.create_token(sentence.id, %{position: 0, surface: "词"})
      assert "has already been taken" in errors_on(changeset).position
    end

    test "tokens validate required fields, HSK level, and FKs", %{sentence: sentence} do
      assert {:error, changeset} = Library.create_token(sentence.id, %{position: 1})
      assert "can't be blank" in errors_on(changeset).surface

      assert {:error, changeset} =
               Library.create_token(sentence.id, %{position: 1, surface: "词", hsk_level: 10})

      assert Map.has_key?(errors_on(changeset), :hsk_level)

      assert {:error, changeset} =
               Library.create_token(sentence.id, %{
                 position: 1,
                 surface: "词",
                 dictionary_entry_id: -1
               })

      assert Map.has_key?(errors_on(changeset), :dictionary_entry_id)

      assert {:error, changeset} = Library.create_token(-1, %{position: 1, surface: "词"})
      assert Map.has_key?(errors_on(changeset), :sentence_id)
    end

    test "tokens allow nil dictionary_entry_id and nil HSK level", %{sentence: sentence} do
      assert {:ok, %Token{} = token} =
               Library.create_token(sentence.id, %{
                 position: 3,
                 surface: "张三",
                 dictionary_entry_id: nil,
                 hsk_level: nil
               })

      assert token.dictionary_entry_id == nil
      assert token.hsk_level == nil
    end

    test "deleting a story cascades chapters, sentences, and tokens", %{
      story: story,
      sentence: sentence
    } do
      token = token_fixture(sentence)

      Repo.delete!(story)

      assert Repo.get(Story, story.id) == nil
      assert Repo.all(Chapter) == []
      assert Repo.all(Sentence) == []
      assert Repo.get(Token, token.id) == nil
    end

    test "deleting a dictionary entry nullifies token references", %{sentence: sentence} do
      entry = dictionary_entry_fixture()
      token = token_fixture(sentence, %{dictionary_entry_id: entry.id})

      Repo.delete!(entry)

      assert Repo.get(Token, token.id).dictionary_entry_id == nil
    end
  end

  describe "get_word_audio/1" do
    test "returns the sentence clip key and token offsets for a dictionary entry" do
      story = story_fixture(%{status: "published"})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          audio_url: "seed/audio/hsk1-1/chapter-1/sentence-1.mp3"
        })

      entry = dictionary_entry_fixture()

      token_fixture(sentence, %{
        dictionary_entry_id: entry.id,
        start_ms: 50,
        end_ms: 188
      })

      assert Library.get_word_audio(entry.id) == %{
               audio_key: "seed/audio/hsk1-1/chapter-1/sentence-1.mp3",
               start_ms: 50,
               end_ms: 188
             }
    end

    test "prefers published stories and ignores tokens without usable audio" do
      entry = dictionary_entry_fixture()

      draft = story_fixture(%{status: "draft"})
      draft_chapter = chapter_fixture(draft)

      draft_sentence =
        sentence_fixture(draft_chapter, %{audio_url: "seed/audio/draft.mp3"})

      token_fixture(draft_sentence, %{dictionary_entry_id: entry.id, start_ms: 0, end_ms: 300})

      silent_chapter = chapter_fixture(story_fixture(%{status: "published"}))
      silent_sentence = sentence_fixture(silent_chapter, %{audio_url: nil})
      token_fixture(silent_sentence, %{dictionary_entry_id: entry.id, start_ms: 0, end_ms: 300})

      published = story_fixture(%{status: "published"})
      published_chapter = chapter_fixture(published)

      published_sentence =
        sentence_fixture(published_chapter, %{audio_url: "seed/audio/published.mp3"})

      token_fixture(published_sentence, %{
        dictionary_entry_id: entry.id,
        start_ms: 200,
        end_ms: 450
      })

      assert Library.get_word_audio(entry.id) == %{
               audio_key: "seed/audio/published.mp3",
               start_ms: 200,
               end_ms: 450
             }
    end

    test "prefers the standalone word clip when dictionary_entries.audio_url is set" do
      entry =
        dictionary_entry_fixture(%{
          audio_url: "seed/audio/words/apple.mp3"
        })

      story = story_fixture(%{status: "published"})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter, %{audio_url: "seed/audio/legacy/sentence-1.mp3"})

      token_fixture(sentence, %{dictionary_entry_id: entry.id, start_ms: 50, end_ms: 188})

      assert Library.get_word_audio(entry.id) == %{
               audio_key: "seed/audio/words/apple.mp3",
               start_ms: 0,
               end_ms: 0
             }
    end

    test "falls back to the sentence clip when a standalone clip is missing from storage" do
      entry =
        dictionary_entry_fixture(%{
          audio_url: "seed/audio/words/missing.mp3"
        })

      story = story_fixture(%{status: "published"})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter, %{audio_url: "seed/audio/legacy/sentence-1.mp3"})
      token_fixture(sentence, %{dictionary_entry_id: entry.id, start_ms: 50, end_ms: 188})

      old_storage = Application.get_env(:language_app, LanguageApp.Storage)
      old_missing = Application.get_env(:language_app, :storage_stub_missing)

      on_exit(fn ->
        restore_env(LanguageApp.Storage, old_storage)
        restore_env(:storage_stub_missing, old_missing)
      end)

      Application.put_env(:language_app, LanguageApp.Storage, adapter: LanguageApp.StorageStub)

      Application.put_env(:language_app, :storage_stub_missing, ["seed/audio/words/missing.mp3"])

      assert Library.get_word_audio(entry.id) == %{
               audio_key: "seed/audio/legacy/sentence-1.mp3",
               start_ms: 50,
               end_ms: 188
             }

      Application.put_env(:language_app, :storage_stub_missing, [])

      assert Library.get_word_audio(entry.id) == %{
               audio_key: "seed/audio/words/missing.mp3",
               start_ms: 0,
               end_ms: 0
             }
    end

    test "returns nil when the entry has no usable audio" do
      assert Library.get_word_audio(-1) == nil
      assert Library.get_word_audio(nil) == nil
    end
  end

  describe "get_sentence_audio/1" do
    test "prefers the sentence clip and plays it in full" do
      chapter = chapter_fixture(story_fixture())

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "我吃苹果。",
          audio_url: "seed/audio/story/chapter-1/sentence-1.mp3",
          audio_start_ms: 1000,
          audio_end_ms: 2000
        })

      assert Library.get_sentence_audio(sentence.id) == %{
               sentence_id: sentence.id,
               zh_text: "我吃苹果。",
               audio_key: "seed/audio/story/chapter-1/sentence-1.mp3",
               start_ms: 0,
               end_ms: nil
             }
    end

    test "falls back to chapter audio offsets when no sentence clip exists" do
      chapter = chapter_fixture(story_fixture(), %{audio_url: "seed/audio/story/chapter-1.mp3"})

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "早上好。",
          audio_url: nil,
          audio_start_ms: 500,
          audio_end_ms: 1500
        })

      assert Library.get_sentence_audio(sentence.id) == %{
               sentence_id: sentence.id,
               zh_text: "早上好。",
               audio_key: "seed/audio/story/chapter-1.mp3",
               start_ms: 500,
               end_ms: 1500
             }
    end

    test "returns nil when the sentence has no usable audio" do
      chapter = chapter_fixture(story_fixture(), %{audio_url: nil})
      sentence = sentence_fixture(chapter, %{audio_url: nil})

      assert Library.get_sentence_audio(sentence.id) == nil
      assert Library.get_sentence_audio(999_999) == nil
      assert Library.get_sentence_audio(nil) == nil
    end
  end

  describe "user story progress" do
    setup do
      %{user: user_fixture(), story: story_with_content_fixture()}
    end

    test "get_user_story_progress/2 returns nil when no progress exists", %{
      user: user,
      story: story
    } do
      assert Library.get_user_story_progress(user.id, story.id) == nil
    end

    test "update_user_story_progress/3 creates progress with defaults and preloads on read", %{
      user: user,
      story: story
    } do
      [chapter] = story.chapters
      [sentence] = chapter.sentences

      assert {:ok, %UserStoryProgress{} = progress} =
               Library.update_user_story_progress(user.id, story.id, %{
                 chapter_id: chapter.id,
                 sentence_id: sentence.id,
                 percent_complete: 42.5
               })

      assert progress.user_id == user.id
      assert progress.story_id == story.id
      assert progress.chapter_id == chapter.id
      assert progress.sentence_id == sentence.id
      assert progress.percent_complete == 42.5
      assert %DateTime{} = progress.last_read_at
      assert progress.completed_at == nil

      loaded = Library.get_user_story_progress(user.id, story.id)
      assert loaded.id == progress.id
      assert loaded.chapter.id == chapter.id
      assert loaded.sentence.id == sentence.id
    end

    test "update_user_story_progress/3 updates an existing row without duplicating", %{
      user: user,
      story: story
    } do
      {:ok, first} =
        Library.update_user_story_progress(user.id, story.id, %{percent_complete: 10.0})

      completed_at = ~U[2026-01-10 10:00:00Z]
      last_read_at = ~U[2026-01-10 11:00:00Z]

      assert {:ok, second} =
               Library.update_user_story_progress(user.id, story.id, %{
                 percent_complete: 100.0,
                 completed_at: completed_at,
                 last_read_at: last_read_at
               })

      assert second.id == first.id
      assert second.percent_complete == 100.0
      assert second.completed_at == completed_at
      assert second.last_read_at == last_read_at
      assert Repo.aggregate(UserStoryProgress, :count, :id) == 1
    end

    test "update_user_story_progress/3 validates percent_complete range", %{
      user: user,
      story: story
    } do
      assert {:error, changeset} =
               Library.update_user_story_progress(user.id, story.id, %{percent_complete: 100.1})

      assert Map.has_key?(errors_on(changeset), :percent_complete)

      assert {:error, changeset} =
               Library.update_user_story_progress(user.id, story.id, %{percent_complete: -0.1})

      assert Map.has_key?(errors_on(changeset), :percent_complete)
    end

    test "update_user_story_progress/3 returns errors for invalid foreign keys", %{
      user: user,
      story: story
    } do
      assert {:error, changeset} =
               Library.update_user_story_progress(-1, story.id, %{percent_complete: 5.0})

      assert Map.has_key?(errors_on(changeset), :user_id)

      assert {:error, changeset} =
               Library.update_user_story_progress(user.id, -1, %{percent_complete: 5.0})

      assert Map.has_key?(errors_on(changeset), :story_id)

      assert {:error, changeset} =
               Library.update_user_story_progress(user.id, story.id, %{chapter_id: -1})

      assert Map.has_key?(errors_on(changeset), :chapter_id)
    end

    test "the database enforces unique (user_id, story_id)", %{user: user, story: story} do
      {:ok, _} = Library.update_user_story_progress(user.id, story.id, %{percent_complete: 1.0})

      duplicate =
        %UserStoryProgress{user_id: user.id, story_id: story.id}
        |> UserStoryProgress.changeset(%{})
        |> Repo.insert()

      assert {:error, changeset} = duplicate
      assert "has already been taken" in errors_on(changeset).story_id
    end

    test "list_user_story_progress/1 lists with preloads ordered by last_read_at", %{
      user: user,
      story: story
    } do
      other_story = story_with_content_fixture()

      {:ok, older} =
        Library.update_user_story_progress(user.id, story.id, %{
          percent_complete: 20.0,
          last_read_at: ~U[2026-01-01 00:00:00Z]
        })

      {:ok, newer} =
        Library.update_user_story_progress(user.id, other_story.id, %{
          percent_complete: 50.0,
          last_read_at: ~U[2026-01-02 00:00:00Z]
        })

      rows = Library.list_user_story_progress(user.id)
      assert Enum.map(rows, & &1.id) == [newer.id, older.id]
      assert Enum.all?(rows, &(&1.story != nil))
    end
  end

  describe "story_known_word_stats/2" do
    test "counts distinct story words and the user's known status per story" do
      user = user_fixture()
      other_user = user_fixture()
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter)

      entry_one = dictionary_entry_fixture(%{simplified: "你好", hsk_level: 1})
      entry_two = dictionary_entry_fixture(%{simplified: "世界", hsk_level: 1})
      entry_three = dictionary_entry_fixture(%{simplified: "学校", hsk_level: 1})

      token_fixture(sentence, %{dictionary_entry_id: entry_one.id, hsk_level: 1})
      token_fixture(sentence, %{dictionary_entry_id: entry_one.id, hsk_level: 1})
      token_fixture(sentence, %{dictionary_entry_id: entry_two.id, hsk_level: 1})
      token_fixture(sentence, %{dictionary_entry_id: entry_three.id, hsk_level: 1})

      {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry_one.id, "known")
      {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry_two.id, "learning")

      assert Library.story_known_word_stats(user.id, [story.id])[story.id] == %{
               known: 1,
               total: 3,
               percent: 33
             }

      assert Library.story_known_word_stats(other_user.id, [story.id])[story.id] == %{
               known: 0,
               total: 3,
               percent: 0
             }

      assert Library.story_known_word_stats(user.id, []) == %{}
      assert Library.story_known_word_stats(user.id, [999_999])[999_999].percent == 0
    end
  end

  describe "search_story_matches/2" do
    setup do
      apple =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          traditional: "蘋果",
          pinyin: "píng guǒ",
          definitions: ["apple", "fruit"],
          hsk_level: 1
        })

      banana =
        dictionary_entry_fixture(%{
          simplified: "香蕉",
          pinyin: "xiāng jiāo",
          definitions: ["banana"],
          hsk_level: 1
        })

      high = story_fixture(%{title_zh: "高频故事", title_en: "High Frequency", status: "published"})
      high_chapter = chapter_fixture(high)

      high_sentence_one =
        sentence_fixture(high_chapter, %{
          zh_text: "我吃苹果。",
          pinyin: "wǒ chī píng guǒ.",
          en_text: "I eat an apple."
        })

      token_fixture(high_sentence_one, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      token_fixture(high_sentence_one, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      high_sentence_two =
        sentence_fixture(high_chapter, %{
          zh_text: "苹果很甜。",
          pinyin: "píng guǒ hěn tián.",
          en_text: "The apple is sweet."
        })

      token_fixture(high_sentence_two, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      low = story_fixture(%{title_zh: "低频故事", title_en: "Low Frequency", status: "published"})
      low_chapter = chapter_fixture(low)

      low_sentence =
        sentence_fixture(low_chapter, %{
          zh_text: "一个苹果。",
          pinyin: "yí gè píng guǒ.",
          en_text: "One apple."
        })

      token_fixture(low_sentence, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      other = story_fixture(%{title_zh: "其他故事", title_en: "Other Story", status: "published"})
      other_chapter = chapter_fixture(other)

      other_sentence =
        sentence_fixture(other_chapter, %{
          zh_text: "我吃香蕉。",
          pinyin: "wǒ chī xiāng jiāo.",
          en_text: "I eat a banana."
        })

      token_fixture(other_sentence, %{
        surface: "香蕉",
        pinyin: "xiāng jiāo",
        dictionary_entry_id: banana.id
      })

      draft = story_fixture(%{title_zh: "草稿", title_en: "Draft", status: "draft"})
      draft_chapter = chapter_fixture(draft)
      draft_sentence = sentence_fixture(draft_chapter)

      token_fixture(draft_sentence, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      title_only =
        story_fixture(%{
          title_zh: "果园",
          title_en: "Apple Orchard",
          status: "published"
        })

      sentence_only =
        story_fixture(%{title_zh: "火龙果故事", title_en: "Tropical", status: "published"})

      sentence_only_chapter = chapter_fixture(sentence_only)

      sentence_only_sentence =
        sentence_fixture(sentence_only_chapter, %{
          zh_text: "我们看见火龙果。",
          pinyin: "wǒ men kàn jiàn huǒ lóng guǒ.",
          en_text: "We saw a dragonfruit."
        })

      token_fixture(sentence_only_sentence, %{
        surface: "我们",
        pinyin: "wǒ men",
        dictionary_entry_id:
          dictionary_entry_fixture(%{simplified: "我们", pinyin: "wǒ men", definitions: ["we"]}).id
      })

      %{
        high: high,
        low: low,
        other: other,
        draft: draft,
        title_only: title_only,
        sentence_only: sentence_only,
        apple: apple
      }
    end

    test "preserves ü when removing pinyin tone accents", %{high: high} do
      nv_entry =
        dictionary_entry_fixture(%{
          simplified: "女",
          pinyin: "nǚ",
          definitions: ["woman"],
          hsk_level: 1
        })

      nu_entry =
        dictionary_entry_fixture(%{
          simplified: "奴",
          pinyin: "nú",
          definitions: ["slave"],
          hsk_level: 1
        })

      nv_story = story_fixture(%{title_zh: "女字故事", title_en: "Woman", status: "published"})
      nv_chapter = chapter_fixture(nv_story)

      nv_sentence =
        sentence_fixture(nv_chapter, %{
          zh_text: "一个女人。",
          pinyin: "yí gè nǚ rén.",
          en_text: "One woman."
        })

      token_fixture(nv_sentence, %{
        surface: "女",
        pinyin: "nǚ",
        dictionary_entry_id: nv_entry.id
      })

      nu_story = story_fixture(%{title_zh: "奴字故事", title_en: "Slave", status: "published"})
      nu_chapter = chapter_fixture(nu_story)

      nu_sentence =
        sentence_fixture(nu_chapter, %{
          zh_text: "一个奴隶。",
          pinyin: "yí gè nú lì.",
          en_text: "One slave."
        })

      token_fixture(nu_sentence, %{
        surface: "奴",
        pinyin: "nú",
        dictionary_entry_id: nu_entry.id
      })

      story_ids = [nv_story.id, nu_story.id]

      nv_matches = Library.search_story_matches("nǚ", story_ids: story_ids)
      assert nv_matches[nv_story.id].count == 1
      refute Map.has_key?(nv_matches, nu_story.id)

      umlaut_matches = Library.search_story_matches("nü", story_ids: story_ids)
      assert umlaut_matches[nv_story.id].count == 1
      refute Map.has_key?(umlaut_matches, nu_story.id)

      nu_matches = Library.search_story_matches("nú", story_ids: story_ids)
      assert nu_matches[nu_story.id].count == 1
      refute Map.has_key?(nu_matches, nv_story.id)

      plain_nu_matches = Library.search_story_matches("nu", story_ids: story_ids)
      assert plain_nu_matches[nu_story.id].count == 1
      refute Map.has_key?(plain_nu_matches, nv_story.id)

      # Existing toneless pinyin matching still works.
      assert Library.search_story_matches("ping guo")[high.id].count == 3
    end

    test "applies sentence-text fallback per sentence rather than per story", %{apple: apple} do
      story = story_fixture(%{title_zh: "混合故事", title_en: "Mixed", status: "published"})
      chapter = chapter_fixture(story)

      token_sentence =
        sentence_fixture(chapter, %{
          position: 0,
          zh_text: "我吃苹果。",
          pinyin: "wǒ chī píng guǒ.",
          en_text: "I eat an apple."
        })

      token_fixture(token_sentence, %{
        position: 0,
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      sentence_fixture(chapter, %{
        position: 1,
        zh_text: "苹果很甜。",
        pinyin: "píng guǒ hěn tián.",
        en_text: "The apple is sweet."
      })

      sentence_fixture(chapter, %{
        position: 2,
        zh_text: "一个苹果。",
        pinyin: "yí gè píng guǒ.",
        en_text: "One apple."
      })

      matches = Library.search_story_matches("苹果", story_ids: [story.id])
      assert matches[story.id].count == 3
      assert matches[story.id].snippet == "我吃苹果。"
    end

    test "matches characters, toneless pinyin, English definitions, and traditional characters",
         %{high: high, low: low, other: other, draft: draft} do
      for query <- ["苹果", "蘋果", "píng guǒ", "ping guo", "PING", "apple", "APPLE"] do
        matches = Library.search_story_matches(query)

        assert matches[high.id].count == 3, "expected 3 matches for #{inspect(query)}"
        assert matches[low.id].count == 1, "expected 1 match for #{inspect(query)}"
        refute Map.has_key?(matches, other.id)
        refute Map.has_key?(matches, draft.id)
      end

      snippet = Library.search_story_matches("苹果")[high.id].snippet
      assert snippet == "我吃苹果。"
    end

    test "matches title/description and falls back to sentence text", %{
      high: high,
      title_only: title_only,
      sentence_only: sentence_only
    } do
      title_matches = Library.search_story_matches("orchard")
      assert title_matches[title_only.id].title_match?
      assert title_matches[title_only.id].count == 0
      assert title_matches[title_only.id].snippet == nil

      sentence_matches = Library.search_story_matches("dragonfruit")
      assert sentence_matches[sentence_only.id].count == 1
      assert sentence_matches[sentence_only.id].snippet == "我们看见火龙果。"
      refute Map.has_key?(sentence_matches, high.id)
    end

    test "blank queries return no matches and story_ids restricts results", %{
      high: high,
      low: low
    } do
      assert Library.search_story_matches("") == %{}
      assert Library.search_story_matches(nil) == %{}
      assert Library.search_story_matches("   ") == %{}

      restricted = Library.search_story_matches("苹果", story_ids: [low.id])
      assert Map.keys(restricted) == [low.id]
      refute Map.has_key?(restricted, high.id)
      assert Library.search_story_matches("苹果", story_ids: []) == %{}
    end
  end

  defp restore_env(key, nil), do: Application.delete_env(:language_app, key)
  defp restore_env(key, value), do: Application.put_env(:language_app, key, value)
end
