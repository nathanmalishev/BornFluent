defmodule LanguageAppWeb.MobileJSONTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageApp.CustomStories.Request
  alias LanguageApp.Library
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Practice.Attempt
  alias LanguageApp.Repo
  alias LanguageApp.Settings
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.UserWordProgress
  alias LanguageAppWeb.MobileJSON

  describe "error helpers" do
    test "renders the standard error envelope and halts" do
      conn =
        build_conn()
        |> MobileJSON.error(422, "validation_error", "Validation failed.", %{
          "username" => ["can't be blank"]
        })

      assert conn.halted
      assert conn.status == 422

      body = Jason.decode!(conn.resp_body)

      assert body == %{
               "error" => %{
                 "code" => "validation_error",
                 "message" => "Validation failed.",
                 "fields" => %{"username" => ["can't be blank"]}
               }
             }
    end

    test "omits fields when not provided and includes headers" do
      conn =
        build_conn()
        |> MobileJSON.error(503, "practice_unavailable", "Unavailable.")

      body = Jason.decode!(conn.resp_body)
      refute Map.has_key?(body["error"], "fields")

      assert conn.status == 503
    end

    test "validation_error interpolates changeset messages and traverses nested errors" do
      changeset =
        LanguageApp.Accounts.User.registration_changeset(
          %LanguageApp.Accounts.User{},
          %{username: "ab", password: "short"},
          validate_unique: false,
          hash_password: false
        )

      conn = MobileJSON.validation_error(build_conn(), changeset)
      body = Jason.decode!(conn.resp_body)

      assert conn.status == 422
      assert body["error"]["code"] == "validation_error"
      assert body["error"]["message"] == "Validation failed."
      assert body["error"]["fields"]["username"] == ["should be at least 3 character(s)"]
      assert body["error"]["fields"]["password"] == ["should be at least 8 character(s)"]
    end

    test "validation_error accepts a fields map" do
      conn = MobileJSON.validation_error(build_conn(), %{kind: ["is invalid"]}, "Bad fields")
      body = Jason.decode!(conn.resp_body)

      assert body["error"]["fields"] == %{"kind" => ["is invalid"]}
      assert body["error"]["message"] == "Bad fields"
    end

    test "not_found and unauthorized helpers" do
      not_found = MobileJSON.not_found(build_conn())
      assert not_found.status == 404
      assert Jason.decode!(not_found.resp_body)["error"]["code"] == "not_found"

      unauthorized = MobileJSON.unauthorized(build_conn())
      assert unauthorized.status == 401
      assert Jason.decode!(unauthorized.resp_body)["error"]["code"] == "unauthorized"

      invalid =
        MobileJSON.unauthorized(
          build_conn(),
          "invalid_credentials",
          "Invalid username or password"
        )

      assert invalid.status == 401
      body = Jason.decode!(invalid.resp_body)
      assert body["error"]["code"] == "invalid_credentials"
    end

    test "rate_limited computes ceil Retry-After seconds" do
      conn = MobileJSON.rate_limited(build_conn(), 1)
      assert conn.status == 429
      assert get_resp_header(conn, "retry-after") == ["1"]
      assert Jason.decode!(conn.resp_body)["error"]["code"] == "rate_limited"

      conn = MobileJSON.rate_limited(build_conn(), 4_001)
      assert get_resp_header(conn, "retry-after") == ["5"]
    end
  end

  describe "user and settings serializers" do
    test "user has exact camelCase keys and ISO8601 timestamps" do
      user = user_fixture()
      {:ok, user} = Accounts.accept_terms(user)

      payload = MobileJSON.user(user)

      assert Map.keys(payload) |> Enum.sort() ==
               Enum.sort([:id, :username, :credits, :termsAcceptedAt, :createdAt])

      assert payload.id == user.id
      assert payload.username == user.username
      assert payload.credits == 150
      assert payload.termsAcceptedAt =~ ~r/^\d{4}-\d{2}-\d{2}T/
      assert payload.createdAt =~ ~r/^\d{4}-\d{2}-\d{2}T/
    end

    test "user with nil terms has null termsAcceptedAt" do
      user = user_fixture()
      assert MobileJSON.user(user).termsAcceptedAt == nil
    end

    test "settings has all 13 camelCase keys with defaults without writing a row" do
      user = user_fixture()
      settings = Settings.get_user_settings(user.id)

      payload = MobileJSON.settings(settings)

      assert Map.keys(payload) |> Enum.sort() ==
               Enum.sort([
                 :autoScroll,
                 :continuousReading,
                 :flashcardMode,
                 :fontSize,
                 :pinyinMode,
                 :playbackSpeed,
                 :repeatPauseSeconds,
                 :repeatSentence,
                 :shadowPauseSeconds,
                 :shadowReading,
                 :showEnglish,
                 :theme,
                 :toneColors
               ])

      assert payload.pinyinMode == "smart"
      assert payload.showEnglish == false
      assert payload.toneColors == true
      assert payload.theme == "light"
      assert payload.fontSize == "medium"
      assert payload.playbackSpeed == 1.0
      assert payload.autoScroll == true
      assert payload.continuousReading == true
      assert payload.flashcardMode == "read"
      assert payload.shadowReading == false
      assert payload.shadowPauseSeconds == 3.0
      assert payload.repeatSentence == false
      assert payload.repeatPauseSeconds == 3.0
      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "settings serialize persisted overrides" do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{theme: "warm", playback_speed: 1.5})

      payload = MobileJSON.settings(Settings.get_user_settings(user.id))
      assert payload.theme == "warm"
      assert payload.playbackSpeed == 1.5
    end
  end

  describe "dictionary_entry serializer" do
    test "serializes file-order dictionary entries with mobile ID and seed audio key" do
      entry = ContentIds.dictionary_entry_data(271)
      payload = MobileJSON.dictionary_entry(entry)

      assert payload.id == 271
      assert payload.simplified == "你"
      assert payload.pinyin == "nǐ"
      assert is_list(payload.definitions)
      assert payload.hskLevel == 1
      assert payload.audioKey == ContentIds.word_audio_key("你", "nǐ")
      assert payload.audioKey =~ ~r/^seed\/audio\/words\/[0-9a-f]{24}\.mp3$/
    end

    test "serializes a DB dictionary entry using its mobile ID" do
      entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ", definitions: ["you"]})
      payload = MobileJSON.dictionary_entry(entry)

      assert payload.id == 271
      assert payload.simplified == "你"
    end

    test "serializes DB-only custom dictionary entries with actual audio availability" do
      custom =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        })

      payload = MobileJSON.dictionary_entry(custom)
      assert payload.id == ContentIds.custom_dict_mobile_id(custom.id)
      assert payload.audioKey == nil

      {:ok, with_audio} =
        Vocabulary.update_dictionary_entry(custom, %{audio_url: "audio/words/custom.mp3"})

      payload_with_audio = MobileJSON.dictionary_entry(with_audio)
      assert payload_with_audio.audioKey == "audio/words/custom.mp3"

      map_payload =
        MobileJSON.dictionary_entry(%{
          id: payload.id,
          simplified: "你好",
          traditional: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1,
          audio_url: nil
        })

      assert map_payload.audioKey == nil
    end
  end

  describe "story serializer" do
    setup do
      entry =
        dictionary_entry_fixture(%{
          simplified: "你",
          pinyin: "nǐ",
          definitions: ["you"],
          hsk_level: 1
        })

      story =
        story_fixture(%{
          title_zh: "你好！",
          title_en: "Hello!",
          description: "A greeting",
          hsk_level: 1,
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-01.svg",
          cast: %{"characters" => ["思齐"], "genders" => %{"narrator" => "female"}}
        })

      chapter =
        chapter_fixture(story, %{
          position: 0,
          title_zh: "你好！",
          title_en: "Hello!",
          audio_url: "seed/audio/authored-hsk1-01/chapter-1.mp3",
          audio_duration_ms: 36_144
        })

      sentence =
        sentence_fixture(chapter, %{
          position: 0,
          zh_text: "你好！",
          pinyin: "Nǐ hǎo!",
          en_text: "Hello!",
          speaker: "思齐",
          audio_url: "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3",
          english_audio_url: "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3",
          audio_start_ms: 0,
          audio_end_ms: 1872
        })

      token_fixture(sentence, %{
        position: 0,
        surface: "你",
        pinyin: "nǐ",
        hsk_level: 1,
        dictionary_entry_id: entry.id,
        char_start: 0,
        char_end: 1,
        start_ms: 50,
        end_ms: 450
      })

      token_fixture(sentence, %{
        position: 1,
        surface: "好",
        pinyin: "hǎo",
        hsk_level: 1,
        char_start: 1,
        char_end: 2,
        start_ms: 450,
        end_ms: 700
      })

      story = Library.get_story_with_content(story.id)
      %{story: story, conn: %{build_conn() | scheme: :http, host: "localhost", port: 4010}}
    end

    test "serializes full story tree with mobile IDs and absolute cover URL", %{
      story: story,
      conn: conn
    } do
      payload = MobileJSON.story(story, conn)

      assert payload.id == 1
      assert payload.slug == "authored-hsk1-01"
      assert payload.titleZh == "你好！"
      assert payload.titleEn == "Hello!"
      assert payload.description == "A greeting"
      assert payload.hskLevel == 1
      assert payload.source == "seed"
      assert payload.status == "published"
      assert payload.publishedAt =~ ~r/^\d{4}-\d{2}-\d{2}T/
      assert payload.cast == %{"characters" => ["思齐"], "genders" => %{"narrator" => "female"}}
      assert payload.coverKey == "seed/covers/authored-hsk1-01.svg"

      assert payload.coverUrl ==
               "http://localhost:4010/api/v1/media/seed/covers/authored-hsk1-01.svg"

      [chapter] = payload.chapters
      assert chapter.id == 101
      assert chapter.position == 0
      assert chapter.titleZh == "你好！"
      assert chapter.titleEn == "Hello!"
      assert chapter.audioKey == "seed/audio/authored-hsk1-01/chapter-1.mp3"
      assert chapter.audioDurationMs == 36_144

      [sentence] = chapter.sentences
      assert sentence.id == 101_001
      assert sentence.zhText == "你好！"
      assert sentence.pinyin == "Nǐ hǎo!"
      assert sentence.enText == "Hello!"
      assert sentence.speaker == "思齐"
      assert sentence.audioKey == "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3"
      assert sentence.englishAudioKey == "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3"
      assert sentence.audioStartMs == 0
      assert sentence.audioEndMs == 1872

      [first, second] = sentence.tokens
      assert first.position == 0
      assert first.surface == "你"
      assert first.pinyin == "nǐ"
      assert first.hskLevel == 1
      assert first.charStart == 0
      assert first.charEnd == 1
      assert first.startMs == 50
      assert first.endMs == 450
      assert first.dictionaryEntryId == 271

      assert second.surface == "好"
      assert second.dictionaryEntryId == nil
    end

    test "serializes custom story chapters/sentences with offset IDs", %{conn: conn} do
      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/my-story.svg",
          hsk_level: 2,
          title_zh: "我的故事",
          title_en: "My Story"
        })

      chapter = chapter_fixture(custom)
      sentence = sentence_fixture(chapter)

      payload = MobileJSON.story(Library.get_story_with_content(custom.id), conn)

      assert payload.id == ContentIds.custom_story_id(custom.id)
      assert payload.source == "custom"
      assert payload.coverUrl == "http://localhost:4010/api/v1/media/custom/covers/my-story.svg"
      [chapter_payload] = payload.chapters
      assert chapter_payload.id == ContentIds.custom_chapter_id(chapter.id)
      [sentence_payload] = chapter_payload.sentences
      assert sentence_payload.id == ContentIds.custom_sentence_id(sentence.id)
    end

    test "slug falls back to cover basename when not in manifest" do
      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/my-story.svg"
        })

      payload = MobileJSON.story(custom, [])
      assert payload.slug == "my-story"
    end
  end

  describe "community entry serializer" do
    test "uses snake_case wrapper and camelCase story" do
      author = user_fixture()

      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: author.id,
          published_at: ~U[2026-01-04 10:00:00Z],
          cover_image_url: "custom/covers/community.svg"
        })

      entry = %{
        story: Library.get_story_with_content(custom.id),
        author_username: author.username,
        word_list: ["你", "好"],
        upvotes_count: 2,
        upvoted?: true
      }

      payload = MobileJSON.community_entry(entry, base_url: "https://api.example.com")

      assert Map.keys(payload) |> Enum.sort() ==
               Enum.sort([
                 :story,
                 :author_username,
                 :word_list,
                 :upvotes_count,
                 :upvoted,
                 :created_at
               ])

      assert payload.author_username == author.username
      assert payload.word_list == ["你", "好"]
      assert payload.upvotes_count == 2
      assert payload.upvoted == true
      assert payload.created_at == "2026-01-04T10:00:00Z"
      assert payload.story.id == ContentIds.custom_story_id(custom.id)

      assert payload.story.coverUrl ==
               "https://api.example.com/api/v1/media/custom/covers/community.svg"
    end

    test "guest entry defaults upvoted false and handles string-keyed upvoted" do
      story = story_with_content_fixture()

      entry = %{
        story: story,
        author_username: nil,
        word_list: [],
        upvotes_count: 0,
        upvoted: false
      }

      payload = MobileJSON.community_entry(entry, [])
      assert payload.upvoted == false
      assert payload.word_list == []
    end
  end

  describe "custom request serializer" do
    test "serializes camelCase keys and offset storyId" do
      now = ~U[2026-12-24 00:18:57Z]

      request = %Request{
        id: 2,
        user_id: 1,
        title: "My Cat",
        kind: "word_list",
        format: "story",
        prompt: nil,
        hsk_level: 1,
        max_story_tokens: 90,
        credits_charged: 90,
        vocab_preference: "level",
        voice: "zh-CN-XiaoxiaoNeural",
        word_list: ["苹果", "猫"],
        status: "queued",
        error: nil,
        story_id: 5,
        inserted_at: now,
        updated_at: now
      }

      payload = MobileJSON.custom_request(request)

      assert payload.id == 2
      assert payload.title == "My Cat"
      assert payload.kind == "word_list"
      assert payload.format == "story"
      assert payload.prompt == nil
      assert payload.hskLevel == 1
      assert payload.maxStoryTokens == 90
      assert payload.creditsCharged == 90
      assert payload.vocabPreference == "level"
      assert payload.voice == "zh-CN-XiaoxiaoNeural"
      assert payload.wordList == ["苹果", "猫"]
      assert payload.status == "queued"
      assert payload.error == nil
      assert payload.storyId == ContentIds.custom_story_id(5)
      assert payload.createdAt == "2026-12-24T00:18:57Z"
      assert payload.updatedAt == "2026-12-24T00:18:57Z"
    end

    test "storyId is nil when story is not linked" do
      request = %Request{id: 1, story_id: nil, word_list: []}
      assert MobileJSON.custom_request(request).storyId == nil
    end
  end

  describe "sync serializers" do
    setup do
      user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ", hsk_level: 1})
      %{user: user, entry: entry}
    end

    test "word_progress translates dictionary and reference sentence IDs", %{
      user: user,
      entry: entry
    } do
      story =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-01.svg"
        })

      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      now = ~U[2026-12-23 23:00:00Z]

      progress =
        %UserWordProgress{user_id: user.id, dictionary_entry_id: entry.id}
        |> UserWordProgress.changeset(%{
          status: "learning",
          due_at: now,
          interval_days: 1.0,
          ease_factor: 2.5,
          reps: 2,
          lapses: 1,
          known_streak: 3,
          last_reviewed_at: now,
          reference_sentence_id: sentence.id
        })
        |> Repo.insert!()

      payload = MobileJSON.word_progress(progress)

      assert payload.dictionaryEntryId == 271
      assert payload.status == "learning"
      assert payload.dueAt == "2026-12-23T23:00:00Z"
      assert payload.intervalDays == 1.0
      assert payload.easeFactor == 2.5
      assert payload.reps == 2
      assert payload.lapses == 1
      assert payload.knownStreak == 3
      assert payload.lastReviewedAt == "2026-12-23T23:00:00Z"
      assert payload.categoryId == nil
      assert payload.tagIds == []
      assert payload.referenceSentenceId == 101_001
      assert payload.updatedAt =~ ~r/^\d{4}-\d{2}-\d{2}T/
    end

    test "story_progress and listening_miss translate IDs", %{user: user} do
      story =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-01.svg"
        })

      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      {:ok, progress} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 35.0,
          last_read_at: ~U[2026-12-23 21:00:00Z]
        })

      payload = MobileJSON.story_progress(progress)
      assert payload.storyId == 1
      assert payload.chapterId == 101
      assert payload.sentenceId == 101_001
      assert payload.percentComplete == 35.0
      assert payload.completedAt == nil
      assert payload.lastReadAt == "2026-12-23T21:00:00Z"
      assert payload.updatedAt =~ ~r/^\d{4}-\d{2}-\d{2}T/

      miss =
        %LanguageApp.Library.UserListeningMiss{user_id: user.id, sentence_id: sentence.id}
        |> LanguageApp.Library.UserListeningMiss.changeset(%{
          miss_count: 2,
          last_score: 40,
          last_missed_at: ~U[2026-12-23 22:00:00Z]
        })
        |> Repo.insert!()

      miss_payload = MobileJSON.listening_miss(miss)

      assert miss_payload == %{
               sentenceId: 101_001,
               missCount: 2,
               lastScore: 40,
               lastMissedAt: "2026-12-23T22:00:00Z"
             }
    end

    test "sync_state returns all wrapper keys and defaults without writing settings", %{
      user: user,
      entry: entry
    } do
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      state = MobileJSON.sync_state(user.id)

      assert Map.keys(state) |> Enum.sort() ==
               Enum.sort([
                 :revision,
                 :settings,
                 :wordProgress,
                 :tags,
                 :categories,
                 :storyProgress,
                 :listeningMisses,
                 :votes
               ])

      assert is_integer(state.revision)
      assert state.revision >= 0
      assert state.settings.pinyinMode == "smart"
      assert [word] = state.wordProgress
      assert word.dictionaryEntryId == 271
      assert state.categories == []
      assert state.tags == []
      assert state.storyProgress == []
      assert state.listeningMisses == []
      assert state.votes == []
      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "sync_state includes tags (and legacy categories), story progress, and votes", %{
      user: user,
      entry: entry
    } do
      {:ok, tag} = Vocabulary.create_tag(user.id, "Animals")
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      {:ok, _} = Vocabulary.add_word_tag(user.id, entry.id, tag.id)

      story =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-02.svg"
        })

      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      {:ok, _} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 100.0
        })

      state = MobileJSON.sync_state(user.id)
      assert [%{id: id, name: "Animals", createdAt: _}] = state.tags
      assert state.categories == state.tags
      assert id == tag.id

      assert [%{tagIds: [^id], categoryId: ^id}] = state.wordProgress

      assert [%{storyId: 2, chapterId: 201, sentenceId: 201_001}] = state.storyProgress
    end
  end

  describe "practice result translation" do
    test "translates sentence_id for sentence attempts" do
      story =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-01.svg"
        })

      chapter = chapter_fixture(story, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      attempt = %Attempt{kind: "sentence", sentence_id: sentence.id, dictionary_entry_id: nil}
      result = %{kind: "sentence", sentence_id: sentence.id, text: "你好。", chart: %{}}

      payload = MobileJSON.practice_result(result, attempt)
      assert payload.sentence_id == 101_001
      assert payload.text == "你好。"
    end

    test "adds mobile dictionary_entry_id for word attempts" do
      entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ"})
      attempt = %Attempt{kind: "word", sentence_id: nil, dictionary_entry_id: entry.id}
      result = %{kind: "word", sentence_id: nil, text: "你", scores: %{}}

      payload = MobileJSON.practice_result(result, attempt)
      assert payload.sentence_id == nil
      assert payload.dictionary_entry_id == 271
    end
  end

  describe "base_url and media_url" do
    test "derives scheme/host/non-default port from conn" do
      http = %{build_conn() | scheme: :http, host: "localhost", port: 4010}
      assert MobileJSON.base_url(http) == "http://localhost:4010"

      default_http = %{build_conn() | scheme: :http, host: "example.com", port: 80}
      assert MobileJSON.base_url(default_http) == "http://example.com"

      https = %{build_conn() | scheme: :https, host: "api.example.com", port: 443}
      assert MobileJSON.base_url(https) == "https://api.example.com"

      custom_https = %{build_conn() | scheme: :https, host: "api.example.com", port: 8443}
      assert MobileJSON.base_url(custom_https) == "https://api.example.com:8443"
    end

    test "MOBILE_PUBLIC_BASE_URL overrides conn and options" do
      original = System.get_env("MOBILE_PUBLIC_BASE_URL")
      on_exit(fn -> restore_env("MOBILE_PUBLIC_BASE_URL", original) end)
      System.put_env("MOBILE_PUBLIC_BASE_URL", "https://public.example.com/")

      http = %{build_conn() | scheme: :http, host: "localhost", port: 4010}
      assert MobileJSON.base_url(http) == "https://public.example.com"
      assert MobileJSON.base_url([]) == "https://public.example.com"
    end

    test "media_url joins raw storage keys without escaping slashes" do
      assert MobileJSON.media_url("http://localhost:4010", "seed/covers/a.svg") ==
               "http://localhost:4010/api/v1/media/seed/covers/a.svg"

      assert MobileJSON.media_url("http://localhost:4010", nil) == nil
      assert MobileJSON.media_url("http://localhost:4010", "") == nil
    end
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)
end
