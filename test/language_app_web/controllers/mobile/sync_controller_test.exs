defmodule LanguageAppWeb.Mobile.SyncControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Content.Workers.LookupWordDefinitionsWorker
  alias LanguageApp.CustomStories
  alias LanguageApp.Library
  alias LanguageApp.Library.{ListeningMisses, UserListeningMiss}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary

  setup do
    user = user_fixture()
    {token, _} = Accounts.generate_mobile_token(user)

    entry_ni = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ"})
    entry_xie = dictionary_entry_fixture(%{simplified: "谢谢", pinyin: "xièxie"})
    entry_peng = dictionary_entry_fixture(%{simplified: "朋友", pinyin: "péngyou"})

    story1 =
      story_fixture(%{
        status: "published",
        source: "seed",
        cover_image_url: "seed/covers/authored-hsk1-01.svg",
        title_zh: "你好！",
        hsk_level: 1
      })

    chapter1 = chapter_fixture(story1, %{position: 0})

    sentence1 =
      sentence_fixture(chapter1, %{position: 0, zh_text: "你好！", en_text: "Hello!"})

    story2 =
      story_fixture(%{
        status: "published",
        source: "seed",
        cover_image_url: "seed/covers/authored-hsk1-02.svg",
        title_zh: "你饿吗？",
        hsk_level: 1
      })

    chapter2 = chapter_fixture(story2, %{position: 0})

    %{
      user: user,
      token: token,
      entry_ni: entry_ni,
      entry_xie: entry_xie,
      entry_peng: entry_peng,
      story1: story1,
      chapter1: chapter1,
      sentence1: sentence1,
      story2: story2,
      chapter2: chapter2
    }
  end

  describe "GET /api/v1/sync" do
    test "returns full state in mobile shapes with translated IDs and no settings write", %{
      user: user,
      token: token,
      entry_ni: entry_ni,
      entry_xie: entry_xie,
      entry_peng: entry_peng,
      story1: story1,
      chapter1: chapter1,
      sentence1: sentence1,
      story2: story2,
      chapter2: chapter2
    } do
      {:ok, tag} = Vocabulary.create_tag(user.id, "Animals")

      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")
      {:ok, xie_progress} = Vocabulary.mark_word(user.id, entry_xie.id, "known")

      {:ok, _} = Vocabulary.review_word(user.id, entry_peng.id, :good)

      # Mark learning word now due and reference sentence; attach the tag.
      now = ~U[2026-12-23 23:00:00Z]

      Repo.update_all(
        from(p in LanguageApp.Vocabulary.UserWordProgress,
          where: p.user_id == ^user.id and p.dictionary_entry_id == ^entry_ni.id
        ),
        set: [
          due_at: now,
          reference_sentence_id: sentence1.id,
          updated_at: now
        ]
      )

      {:ok, _progress} = Vocabulary.add_word_tag(user.id, entry_ni.id, tag.id)

      {:ok, _} =
        Library.update_user_story_progress(user.id, story1.id, %{
          chapter_id: chapter1.id,
          sentence_id: sentence1.id,
          percent_complete: 35.0,
          last_read_at: ~U[2026-12-23 21:00:00Z]
        })

      {:ok, _} =
        Library.update_user_story_progress(user.id, story2.id, %{
          chapter_id: chapter2.id,
          percent_complete: 100.0,
          completed_at: ~U[2026-12-23 00:00:00Z],
          last_read_at: ~U[2026-12-23 00:00:00Z]
        })

      miss =
        %LanguageApp.Library.UserListeningMiss{user_id: user.id, sentence_id: sentence1.id}
        |> LanguageApp.Library.UserListeningMiss.changeset(%{
          miss_count: 2,
          last_score: 40,
          last_missed_at: ~U[2026-12-23 22:00:00Z]
        })
        |> Repo.insert!()

      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/liked.svg"
        })

      {:ok, _} = CustomStories.toggle_upvote(custom.id, user.id)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")

      assert conn.status == 200
      body = json_response(conn, 200)

      assert Map.keys(body) |> Enum.sort() ==
               Enum.sort([
                 "revision",
                 "settings",
                 "wordProgress",
                 "tags",
                 "categories",
                 "storyProgress",
                 "listeningMisses",
                 "votes"
               ])

      assert is_integer(body["revision"]) and body["revision"] >= 0
      assert body["settings"]["pinyinMode"] == "smart"
      assert Repo.aggregate(UserSettings, :count, :id) == 0

      assert [%{"id" => cat_id, "name" => "Animals", "createdAt" => created_at}] =
               body["categories"]

      assert body["tags"] == body["categories"]
      assert cat_id == tag.id
      assert is_binary(created_at)

      words = Map.new(body["wordProgress"], &{&1["dictionaryEntryId"], &1})
      assert Map.keys(words) |> Enum.sort() == [271, 284, 410]

      assert words[271]["status"] == "learning"
      assert words[271]["dueAt"] == "2026-12-23T23:00:00Z"
      assert words[271]["categoryId"] == tag.id
      assert words[271]["tagIds"] == [tag.id]
      assert words[271]["referenceSentenceId"] == 101_001
      assert is_binary(words[271]["updatedAt"])

      assert words[410]["status"] == "known"
      assert words[410]["dueAt"] == nil

      assert words[284]["status"] == "learning"
      assert words[284]["reps"] == 1
      assert words[284]["lastReviewedAt"] != nil

      story_rows = Map.new(body["storyProgress"], &{&1["storyId"], &1})
      assert Map.keys(story_rows) |> Enum.sort() == [1, 2]

      assert story_rows[1]["chapterId"] == 101
      assert story_rows[1]["sentenceId"] == 101_001
      assert story_rows[1]["percentComplete"] == 35.0
      assert story_rows[1]["completedAt"] == nil
      assert story_rows[1]["lastReadAt"] == "2026-12-23T21:00:00Z"
      assert is_binary(story_rows[1]["updatedAt"])

      assert story_rows[2]["chapterId"] == 201
      assert story_rows[2]["sentenceId"] == nil
      assert story_rows[2]["percentComplete"] == 100.0
      assert story_rows[2]["completedAt"] == "2026-12-23T00:00:00Z"

      assert [miss_body] = body["listeningMisses"]

      assert miss_body == %{
               "sentenceId" => 101_001,
               "missCount" => 2,
               "lastScore" => 40,
               "lastMissedAt" => "2026-12-23T22:00:00Z"
             }

      assert miss.id
      assert body["votes"] == [ContentIds.custom_story_id(custom.id)]

      assert xie_progress.status == "known"
    end

    test "includes DB-only custom dictionary entries with stable mobile IDs", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      custom_entry =
        dictionary_entry_fixture(%{simplified: "未知词", pinyin: "wèizhīcí", hsk_level: 1})

      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "saved")
      {:ok, _} = Vocabulary.mark_word(user.id, custom_entry.id, "saved")

      custom_mobile_id = ContentIds.custom_dict_mobile_id(custom_entry.id)

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      assert Enum.sort(Enum.map(body["wordProgress"], & &1["dictionaryEntryId"])) ==
               Enum.sort([271, custom_mobile_id])

      custom_word =
        Enum.find(body["wordProgress"], &(&1["dictionaryEntryId"] == custom_mobile_id))

      assert custom_word["status"] == "saved"
      assert Map.has_key?(body, "settings")
      assert Map.has_key?(body, "listeningMisses")
      assert Map.has_key?(body, "votes")

      dictionary_body =
        build_conn()
        |> get("/api/v1/dictionary")
        |> json_response(200)

      dictionary_entry = Enum.find(dictionary_body["entries"], &(&1["id"] == custom_mobile_id))
      assert dictionary_entry["simplified"] == "未知词"
      assert dictionary_entry["pinyin"] == "wèizhīcí"
    end

    test "revision is stable across reads and increases after updates", %{
      user: user,
      token: token
    } do
      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      first = json_response(get(auth, "/api/v1/sync"), 200)
      second = json_response(get(auth, "/api/v1/sync"), 200)
      assert first["revision"] == second["revision"]

      {:ok, _tag} = Vocabulary.create_tag(user.id, "Later")
      future = DateTime.add(DateTime.utc_now(), 60, :second)

      Repo.update_all(
        from(t in Vocabulary.Tag, where: t.user_id == ^user.id),
        set: [updated_at: future]
      )

      third = json_response(get(auth, "/api/v1/sync"), 200)
      assert third["revision"] > first["revision"]
    end

    test "translates custom story/chapter/sentence progress with offset IDs", %{
      user: user,
      token: token
    } do
      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/progress.svg"
        })

      chapter = chapter_fixture(custom, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      {:ok, _} =
        Library.update_user_story_progress(user.id, custom.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 50.0
        })

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")

      body = json_response(conn, 200)
      [row] = body["storyProgress"]

      assert row["storyId"] == ContentIds.custom_story_id(custom.id)
      assert row["chapterId"] == ContentIds.custom_chapter_id(chapter.id)
      assert row["sentenceId"] == ContentIds.custom_sentence_id(sentence.id)
      assert row["storyId"] > 1_000_000
      assert row["chapterId"] > 10_000_000
      assert row["sentenceId"] > 100_000_000
    end

    test "requires authentication" do
      conn = get(build_conn(), "/api/v1/sync")
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end
  end

  describe "POST /api/v1/sync" do
    test "round-trips settings, categories, word/story progress, and listening misses", %{
      user: user,
      token: token,
      entry_ni: entry_ni,
      story1: story1,
      chapter1: chapter1,
      sentence1: sentence1
    } do
      payload = %{
        "baseRevision" => 0,
        "settings" => %{
          "pinyinMode" => "full",
          "showEnglish" => true,
          "theme" => "neon",
          "playbackSpeed" => 999,
          "shadowPauseSeconds" => 5.5,
          "autoScroll" => false
        },
        "categories" => [
          %{"id" => 7, "name" => "  Animals  ", "createdAt" => "2026-01-01T00:00:00Z"},
          %{"id" => 8, "name" => "   "},
          %{"id" => 9, "name" => String.duplicate("x", 41)}
        ],
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "learning",
            "dueAt" => "2026-12-23T23:00:00Z",
            "intervalDays" => 1.0,
            "easeFactor" => 2.5,
            "reps" => 3,
            "lapses" => 1,
            "knownStreak" => 2,
            "lastReviewedAt" => "2026-12-22T10:00:00Z",
            "categoryId" => 7,
            "referenceSentenceId" => 101_001,
            "updatedAt" => "2026-12-23T23:00:00Z"
          },
          %{
            "dictionaryEntryId" => 999_999,
            "status" => "learning",
            "updatedAt" => "2026-12-23T23:00:00Z"
          }
        ],
        "storyProgress" => [
          %{
            "storyId" => 1,
            "chapterId" => 101,
            "sentenceId" => 101_001,
            "percentComplete" => 35.0,
            "completedAt" => nil,
            "lastReadAt" => "2026-12-23T21:00:00Z",
            "updatedAt" => "2026-12-23T21:00:00Z"
          }
        ],
        "listeningMisses" => [
          %{
            "sentenceId" => 101_001,
            "missCount" => 2,
            "lastScore" => 40,
            "lastMissedAt" => "2026-12-23T22:00:00Z"
          }
        ]
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)

      assert conn.status == 200
      body = json_response(conn, 200)
      assert Map.keys(body) |> Enum.sort() == ["applied", "revision", "serverState"]
      assert is_integer(body["revision"]) and body["revision"] >= 0
      assert body["applied"] == 5

      state = body["serverState"]

      # Valid settings applied; invalid values dropped (defaults kept).
      assert state["settings"]["pinyinMode"] == "full"
      assert state["settings"]["showEnglish"] == true
      assert state["settings"]["autoScroll"] == false
      assert state["settings"]["shadowPauseSeconds"] == 5.5
      assert state["settings"]["theme"] == "light"
      assert state["settings"]["playbackSpeed"] == 1.0
      assert Repo.aggregate(UserSettings, :count, :id) == 1

      # Category/tag is created once and referenced by its canonical DB id.
      assert [%{"id" => category_id, "name" => "Animals"}] = state["categories"]
      assert state["tags"] == state["categories"]

      assert [word] = state["wordProgress"]
      assert word["dictionaryEntryId"] == 271
      assert word["status"] == "learning"
      assert word["dueAt"] == "2026-12-23T23:00:00Z"
      assert word["intervalDays"] == 1.0
      assert word["easeFactor"] == 2.5
      assert word["reps"] == 3
      assert word["lapses"] == 1
      assert word["knownStreak"] == 2
      assert word["lastReviewedAt"] == "2026-12-22T10:00:00Z"
      assert word["categoryId"] == category_id
      assert word["tagIds"] == [category_id]
      assert word["referenceSentenceId"] == 101_001

      db_progress =
        Repo.get_by(LanguageApp.Vocabulary.UserWordProgress,
          user_id: user.id,
          dictionary_entry_id: entry_ni.id
        )

      assert Enum.map(Vocabulary.get_user_progress(user.id, entry_ni.id).tags, & &1.id) == [
               category_id
             ]

      assert db_progress.reference_sentence_id == sentence1.id
      assert db_progress.ease_factor == 2.5
      assert db_progress.reps == 3

      assert [story_row] = state["storyProgress"]
      assert story_row["storyId"] == 1
      assert story_row["chapterId"] == 101
      assert story_row["sentenceId"] == 101_001
      assert story_row["percentComplete"] == 35.0
      assert story_row["lastReadAt"] == "2026-12-23T21:00:00Z"

      db_story =
        Repo.get_by(LanguageApp.Library.UserStoryProgress, user_id: user.id, story_id: story1.id)

      assert db_story.chapter_id == chapter1.id
      assert db_story.sentence_id == sentence1.id

      assert [miss] = state["listeningMisses"]
      assert miss["sentenceId"] == 101_001
      assert miss["missCount"] == 2
      assert miss["lastScore"] == 40
      assert miss["lastMissedAt"] == "2026-12-23T22:00:00Z"

      # Subsequent GET returns the identical server state.
      get_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      assert get_body == state
    end

    test "applies last-write-wins and preserves SRS fields from the payload", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      existing =
        %LanguageApp.Vocabulary.UserWordProgress{
          user_id: user.id,
          dictionary_entry_id: entry_ni.id
        }
        |> LanguageApp.Vocabulary.UserWordProgress.changeset(%{
          status: "known",
          interval_days: 2.0,
          ease_factor: 2.1,
          reps: 5,
          lapses: 0,
          known_streak: 5
        })
        |> Repo.insert!()

      new_updated = DateTime.add(DateTime.utc_now(), 60, :second)

      Repo.update_all(
        from(p in LanguageApp.Vocabulary.UserWordProgress, where: p.id == ^existing.id),
        set: [updated_at: new_updated]
      )

      older_payload = %{
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "saved",
            "intervalDays" => 0.0,
            "easeFactor" => 2.5,
            "reps" => 0,
            "lapses" => 0,
            "knownStreak" => 0,
            "updatedAt" => "2020-01-01T00:00:00Z"
          }
        ]
      }

      older =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", older_payload)
        |> json_response(200)

      assert older["applied"] == 0
      assert Repo.get!(LanguageApp.Vocabulary.UserWordProgress, existing.id).status == "known"

      newer_payload = %{
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "needs_practice",
            "dueAt" => "2027-01-02T03:04:05Z",
            "intervalDays" => 4.5,
            "easeFactor" => 2.7,
            "reps" => 8,
            "lapses" => 2,
            "knownStreak" => 4,
            "lastReviewedAt" => "2026-12-30T10:00:00Z",
            "categoryId" => nil,
            "referenceSentenceId" => nil,
            "updatedAt" => DateTime.to_iso8601(new_updated)
          }
        ]
      }

      newer =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", newer_payload)
        |> json_response(200)

      assert newer["applied"] == 1
      reloaded = Repo.get!(LanguageApp.Vocabulary.UserWordProgress, existing.id)
      assert reloaded.status == "needs_practice"
      assert reloaded.due_at == ~U[2027-01-02 03:04:05Z]
      assert reloaded.interval_days == 4.5
      assert reloaded.ease_factor == 2.7
      assert reloaded.reps == 8
      assert reloaded.lapses == 2
      assert reloaded.known_streak == 4
      assert reloaded.last_reviewed_at == ~U[2026-12-30 10:00:00Z]
    end

    test "maps categories by name, nulls unknown category, and skips invalid word rows", %{
      user: user,
      token: token,
      entry_ni: entry_ni,
      entry_xie: entry_xie
    } do
      {:ok, existing_tag} = Vocabulary.create_tag(user.id, "Animals")

      payload = %{
        "categories" => [%{"id" => 99, "name" => "Animals"}],
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "learning",
            "categoryId" => 99,
            "updatedAt" => "2026-12-23T23:00:00Z"
          },
          %{
            "dictionaryEntryId" => 410,
            "status" => "learning",
            "categoryId" => 123_456,
            "updatedAt" => "2026-12-23T23:00:00Z"
          },
          %{
            "dictionaryEntryId" => 271,
            "status" => "bogus-status",
            "updatedAt" => "2026-12-23T23:00:00Z"
          },
          %{
            "dictionaryEntryId" => 271,
            "status" => "learning",
            "referenceSentenceId" => 999_999_999,
            "updatedAt" => "2026-12-23T23:00:00Z"
          }
        ]
      }

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)

      # One tag processed + 2 word rows (invalid rows skipped).
      assert body["applied"] == 3

      words = Map.new(body["serverState"]["wordProgress"], &{&1["dictionaryEntryId"], &1})
      assert words[271]["categoryId"] == existing_tag.id
      assert words[271]["tagIds"] == [existing_tag.id]
      assert words[410]["categoryId"] == nil
      assert words[410]["tagIds"] == []

      db_ni =
        Repo.get_by(LanguageApp.Vocabulary.UserWordProgress,
          user_id: user.id,
          dictionary_entry_id: entry_ni.id
        )

      assert db_ni.status == "learning"

      assert Enum.map(Vocabulary.get_user_progress(user.id, entry_ni.id).tags, & &1.id) == [
               existing_tag.id
             ]

      assert Vocabulary.get_user_progress(user.id, entry_xie.id).tags == []
      assert length(body["serverState"]["tags"]) == 1
      assert length(body["serverState"]["categories"]) == 1
    end

    test "syncs multiple tagIds via the tags field", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      payload = %{
        "tags" => [
          %{"id" => 7, "name" => "Class 5"},
          %{"id" => 8, "name" => "Teacher Mary"}
        ],
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "learning",
            "tagIds" => [7, 8, 999],
            "updatedAt" => "2026-12-23T23:00:00Z"
          }
        ]
      }

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)

      assert body["applied"] == 3
      state = body["serverState"]
      assert Enum.map(state["tags"], & &1["name"]) |> Enum.sort() == ["Class 5", "Teacher Mary"]
      assert state["categories"] == state["tags"]

      class = Enum.find(state["tags"], &(&1["name"] == "Class 5"))
      teacher = Enum.find(state["tags"], &(&1["name"] == "Teacher Mary"))

      [word] = state["wordProgress"]
      assert Enum.sort(word["tagIds"]) == Enum.sort([class["id"], teacher["id"]])
      assert word["categoryId"] == hd(Enum.sort(word["tagIds"]))

      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)

      assert Enum.sort(Enum.map(progress.tags, & &1.id)) ==
               Enum.sort([class["id"], teacher["id"]])
    end

    test "legacy categoryId echo preserves tags; deliberate change replaces primary; null clears",
         %{
           user: user,
           token: token,
           entry_ni: entry_ni
         } do
      {:ok, first} = Vocabulary.create_tag(user.id, "First")
      {:ok, second} = Vocabulary.create_tag(user.id, "Second")
      {:ok, third} = Vocabulary.create_tag(user.id, "Third")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry_ni.id, [first.id, second.id])

      post_row = fn attrs ->
        payload = %{
          "wordProgress" => [
            Map.merge(
              %{"dictionaryEntryId" => 271, "status" => "learning"},
              attrs
            )
          ]
        }

        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      # Unchanged legacy categoryId echo must keep both tags while applying SRS.
      echoed =
        post_row.(%{
          "status" => "known",
          "categoryId" => first.id,
          "updatedAt" => "2030-01-01T00:00:00Z"
        })

      assert echoed["applied"] == 1
      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert progress.status == "known"
      assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([first.id, second.id])

      # Deliberate legacy category change replaces the primary (lowest id) tag
      # and keeps the other tags.
      changed =
        post_row.(%{
          "status" => "learning",
          "categoryId" => third.id,
          "updatedAt" => "2030-01-02T00:00:00Z"
        })

      assert changed["applied"] == 1
      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)

      assert Enum.sort(Enum.map(progress.tags, & &1.id)) ==
               Enum.sort([second.id, third.id])

      refute first.id in Enum.map(progress.tags, & &1.id)

      # Explicit categoryId: null clears all tags.
      cleared =
        post_row.(%{
          "categoryId" => nil,
          "updatedAt" => "2030-01-03T00:00:00Z"
        })

      assert cleared["applied"] == 1
      assert Vocabulary.get_user_progress(user.id, entry_ni.id).tags == []

      # tagIds: [] is also an explicit clear.
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry_ni.id, [first.id, second.id])

      cleared_exact =
        post_row.(%{
          "tagIds" => [],
          "updatedAt" => "2030-01-04T00:00:00Z"
        })

      assert cleared_exact["applied"] == 1
      assert Vocabulary.get_user_progress(user.id, entry_ni.id).tags == []
    end

    test "malformed tagIds and categoryId skip the row instead of clearing tags", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, first} = Vocabulary.create_tag(user.id, "First")
      {:ok, second} = Vocabulary.create_tag(user.id, "Second")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry_ni.id, [first.id, second.id])

      payload = %{
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "known",
            "tagIds" => "bad",
            "updatedAt" => "2030-01-01T00:00:00Z"
          },
          %{
            "dictionaryEntryId" => 271,
            "status" => "known",
            "categoryId" => %{"bad" => 1},
            "updatedAt" => "2030-01-01T00:00:00Z"
          }
        ]
      }

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)

      assert body["applied"] == 0
      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert progress.status == "learning"
      assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([first.id, second.id])
      assert progress.client_updated_at == nil
    end

    test "null tagIds is a no-op even with categoryId null; deleted categoryId keeps survivors",
         %{
           user: user,
           token: token,
           entry_ni: entry_ni
         } do
      {:ok, first} = Vocabulary.create_tag(user.id, "First")
      {:ok, second} = Vocabulary.create_tag(user.id, "Second")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry_ni.id, [first.id, second.id])

      post_row = fn attrs ->
        payload = %{
          "wordProgress" => [
            Map.merge(%{"dictionaryEntryId" => 271, "status" => "learning"}, attrs)
          ]
        }

        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      # Explicit null tagIds leaves tags unchanged even when categoryId is null.
      noop =
        post_row.(%{
          "status" => "known",
          "tagIds" => nil,
          "categoryId" => nil,
          "updatedAt" => "2030-02-01T00:00:00Z"
        })

      assert noop["applied"] == 1
      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert progress.status == "known"
      assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([first.id, second.id])

      # Deleting the referenced legacy category must not clear the surviving tag.
      {:ok, _deleted} = Vocabulary.delete_tag(user.id, first.id)

      after_delete =
        post_row.(%{
          "status" => "learning",
          "categoryId" => first.id,
          "updatedAt" => "2030-02-02T00:00:00Z"
        })

      assert after_delete["applied"] == 1
      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert progress.status == "learning"
      assert Enum.map(progress.tags, & &1.id) == [second.id]
    end

    test "legacy categoryId change is idempotent across retries", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, first} = Vocabulary.create_tag(user.id, "First")
      {:ok, second} = Vocabulary.create_tag(user.id, "Second")
      {:ok, third} = Vocabulary.create_tag(user.id, "Third")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry_ni.id, [first.id, second.id])

      payload = %{
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "learning",
            "categoryId" => third.id,
            "updatedAt" => "2030-03-01T00:00:00Z"
          }
        ]
      }

      send = fn ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      first_resp = send.()
      assert first_resp["applied"] == 1

      after_first = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert Enum.sort(Enum.map(after_first.tags, & &1.id)) == Enum.sort([second.id, third.id])

      second_resp = send.()
      assert second_resp["applied"] == 1

      after_second = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert Enum.sort(Enum.map(after_second.tags, & &1.id)) == Enum.sort([second.id, third.id])
    end

    test "empty Russian snapshot preserves Chinese listening misses and clear watermarks", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      ru_story =
        story_fixture(%{
          status: "published",
          source: "seed",
          language_code: "ru",
          title_zh: "Русская история",
          hsk_level: 1
        })

      ru_chapter = chapter_fixture(ru_story, %{position: 0})

      ru_sentence =
        sentence_fixture(ru_chapter, %{
          position: 0,
          zh_text: "Привет.",
          pinyin: "Приве́т.",
          en_text: "Hello."
        })

      {:ok, _} = ListeningMisses.record_result(user.id, sentence1.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, ru_sentence.id, 40)

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      revision = json_response(get(auth, "/api/v1/sync?language=ru"), 200)["revision"]

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync?language=ru", %{
          "baseRevision" => revision,
          "listeningMisses" => []
        })
        |> json_response(200)

      assert body["serverState"]["listeningMisses"] == []
      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: ru_sentence.id)
      assert Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "legacy Chinese clear watermark still rejects stale miss insertions", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      _ = LanguageApp.MobileAPI.SyncRevision.current(user.id)
      Repo.delete_all(LanguageApp.MobileAPI.ListeningClearWatermark)

      Repo.update_all(
        from(r in LanguageApp.MobileAPI.SyncRevision, where: r.user_id == ^user.id),
        set: [listening_cleared_at: ~U[2026-12-23 12:00:00Z]]
      )

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync?language=zh", %{
          "listeningMisses" => [
            %{
              "sentenceId" => 101_001,
              "missCount" => 1,
              "lastScore" => 40,
              "lastMissedAt" => "2026-12-23T10:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert body["serverState"]["listeningMisses"] == []
      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "stale category snapshot cannot recreate a renamed category or reassign its word", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")

      {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry_ni.id, [food.id])

      snapshot =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      category_snapshot = hd(snapshot["categories"])

      word_snapshot =
        Enum.find(snapshot["wordProgress"], &(&1["dictionaryEntryId"] == 271))

      {:ok, _renamed} = Vocabulary.update_tag(user.id, food.id, %{name: "Meals"})

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => [category_snapshot],
          "wordProgress" => [word_snapshot]
        })
        |> json_response(200)

      assert [%{"id" => id, "name" => "Meals"}] = body["serverState"]["categories"]
      assert id == food.id
      assert Enum.map(Vocabulary.list_tags(user.id), & &1.name) == ["Meals"]

      progress = Vocabulary.get_user_progress(user.id, entry_ni.id)
      assert Enum.map(progress.tags, & &1.id) == [food.id]
    end

    test "stale category snapshot cannot recreate a deleted category", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, hobby} = Vocabulary.create_tag(user.id, "Hobby")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")

      {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry_ni.id, [hobby.id])

      snapshot =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      {:ok, _deleted} = Vocabulary.delete_tag(user.id, hobby.id)

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => snapshot["categories"],
          "wordProgress" => snapshot["wordProgress"]
        })
        |> json_response(200)

      assert body["serverState"]["categories"] == []
      assert body["serverState"]["tags"] == []
      assert Vocabulary.list_tags(user.id) == []
      assert Vocabulary.get_user_progress(user.id, entry_ni.id).tags == []
    end

    test "same-second newer category snapshot can recreate a deleted category name", %{
      user: user,
      token: token
    } do
      Vocabulary.put_tag_tombstone(
        user.id,
        "Food",
        nil,
        ~U[2026-12-29 12:00:00.100000Z]
      )

      stale =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => [
            %{"id" => 7, "name" => "Food", "createdAt" => "2026-12-29T12:00:00.100Z"}
          ]
        })
        |> json_response(200)

      assert stale["serverState"]["categories"] == []
      assert Vocabulary.list_tags(user.id) == []

      newer =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => [
            %{"id" => 7, "name" => "Food", "createdAt" => "2026-12-29T12:00:00.900Z"}
          ]
        })
        |> json_response(200)

      assert [%{"name" => "Food"}] = newer["serverState"]["categories"]
      assert Enum.map(Vocabulary.list_tags(user.id), & &1.name) == ["Food"]
    end

    test "GET round-trip preserves category identity during same-second name reuse", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, original_food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")

      {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry_ni.id, [travel.id])

      {:ok, _meals} = Vocabulary.update_tag(user.id, original_food.id, %{name: "Meals"})
      {:ok, reused} = Vocabulary.update_tag(user.id, travel.id, %{name: "Food"})

      Repo.update_all(
        from(t in LanguageApp.Vocabulary.TagTombstone,
          where: t.user_id == ^user.id and t.name == "Food"
        ),
        set: [changed_at: ~U[2026-12-29 12:00:00.100000Z]]
      )

      Repo.update_all(
        from(c in LanguageApp.Vocabulary.Tag, where: c.id == ^original_food.id),
        set: [updated_at: ~U[2026-12-29 12:00:00.100000Z]]
      )

      Repo.update_all(
        from(c in LanguageApp.Vocabulary.Tag, where: c.id == ^reused.id),
        set: [updated_at: ~U[2026-12-29 12:00:00.900000Z]]
      )

      snapshot =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      food_snapshot = Enum.find(snapshot["categories"], &(&1["name"] == "Food"))
      assert food_snapshot["id"] == reused.id
      assert food_snapshot["updatedAt"] == "2026-12-29T12:00:00.900000Z"

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => snapshot["categories"],
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "learning",
              "categoryId" => food_snapshot["id"],
              "updatedAt" => "2030-01-01T00:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert Enum.map(body["serverState"]["categories"], & &1["name"]) |> Enum.sort() ==
               ["Food", "Meals"]

      tag_ids = Enum.map(Vocabulary.get_user_progress(user.id, entry_ni.id).tags, & &1.id)
      assert tag_ids == [reused.id]
      refute original_food.id in tag_ids
    end

    test "GET round-trip keeps a recreated category after same-second deletion", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, original_food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _deleted} = Vocabulary.delete_tag(user.id, original_food.id)
      {:ok, recreated} = Vocabulary.create_tag(user.id, "Food")

      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")

      {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry_ni.id, [recreated.id])

      Repo.update_all(
        from(t in LanguageApp.Vocabulary.TagTombstone,
          where: t.user_id == ^user.id and t.name == "Food"
        ),
        set: [changed_at: ~U[2026-12-29 12:00:00.100000Z]]
      )

      Repo.update_all(
        from(c in LanguageApp.Vocabulary.Tag, where: c.id == ^recreated.id),
        set: [updated_at: ~U[2026-12-29 12:00:00.900000Z]]
      )

      snapshot =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      food_snapshot = Enum.find(snapshot["categories"], &(&1["name"] == "Food"))
      assert food_snapshot["id"] == recreated.id
      assert food_snapshot["updatedAt"] == "2026-12-29T12:00:00.900000Z"

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => snapshot["categories"],
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "learning",
              "categoryId" => food_snapshot["id"],
              "updatedAt" => "2030-01-01T00:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert [%{"id" => id, "name" => "Food"}] = body["serverState"]["categories"]
      assert id == recreated.id

      assert Enum.map(Vocabulary.get_user_progress(user.id, entry_ni.id).tags, & &1.id) == [
               recreated.id
             ]
    end

    test "retains historical category mapping after a name is created or renamed again", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")

      {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry_ni.id, [food.id])

      {:ok, _} = Vocabulary.update_tag(user.id, food.id, %{name: "Meals"})
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      {:ok, reused} = Vocabulary.update_tag(user.id, travel.id, %{name: "Food"})

      old_snapshot = %{
        "categories" => [
          %{"id" => 7, "name" => "Food", "createdAt" => "2020-01-01T00:00:00Z"}
        ],
        "wordProgress" => [
          %{
            "dictionaryEntryId" => 271,
            "status" => "learning",
            "categoryId" => 7,
            "updatedAt" => "2030-01-01T00:00:00Z"
          }
        ]
      }

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", old_snapshot)
        |> json_response(200)

      assert Enum.map(body["serverState"]["categories"], & &1["name"]) |> Enum.sort() ==
               ["Food", "Meals"]

      assert Enum.find(body["serverState"]["wordProgress"], &(&1["dictionaryEntryId"] == 271))[
               "categoryId"
             ] == food.id

      tag_ids = Enum.map(Vocabulary.get_user_progress(user.id, entry_ni.id).tags, & &1.id)
      assert tag_ids == [food.id]
      refute reused.id in tag_ids
    end

    test "web creation of a reused category name retains historical mapping for old snapshots", %{
      user: user,
      token: token,
      entry_ni: entry_ni
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "learning")

      {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry_ni.id, [food.id])

      {:ok, _} = Vocabulary.update_tag(user.id, food.id, %{name: "Meals"})
      {:ok, new_food} = Vocabulary.create_tag(user.id, "Food")
      assert new_food.id != food.id

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => [
            %{"id" => 7, "name" => "Food", "createdAt" => "2020-01-01T00:00:00Z"}
          ],
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "learning",
              "categoryId" => 7,
              "updatedAt" => "2030-01-01T00:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert Enum.find(body["serverState"]["wordProgress"], &(&1["dictionaryEntryId"] == 271))[
               "categoryId"
             ] == food.id

      refute new_food.id in Enum.map(
               Vocabulary.get_user_progress(user.id, entry_ni.id).tags,
               & &1.id
             )
    end

    test "unchanged older snapshot keeps historical mapping after newer sync reuses name", %{
      user: user,
      token: token
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.update_tag(user.id, food.id, %{name: "Meals"})

      newer =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => [
            %{"id" => 7, "name" => "Food", "createdAt" => "2030-01-01T00:00:00Z"}
          ]
        })
        |> json_response(200)

      assert [new_food] =
               newer["serverState"]["categories"] |> Enum.filter(&(&1["name"] == "Food"))

      assert new_food["id"] != food.id

      older =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "categories" => [
            %{"id" => 9, "name" => "Food", "createdAt" => "2020-01-01T00:00:00Z"}
          ],
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "learning",
              "categoryId" => 9,
              "updatedAt" => "2031-01-01T00:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert Enum.find(older["serverState"]["wordProgress"], &(&1["dictionaryEntryId"] == 271))[
               "categoryId"
             ] == food.id
    end

    test "deleting a category advances durable revision after GET-only sync" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)
      {:ok, category} = Vocabulary.create_tag(user.id, "Temp")

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      before_revision = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      {:ok, _deleted} = Vocabulary.delete_tag(user.id, category.id)

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      after_revision = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      assert after_revision > before_revision
    end

    test "replaces listening misses as an authoritative snapshot and preserves absent word/story rows",
         %{user: user, token: token, entry_ni: entry_ni, sentence1: sentence1} do
      # Add a second seed sentence for the second miss.
      story3 =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-03.svg",
          title_zh: "你是哪国人？",
          hsk_level: 1
        })

      chapter3 = chapter_fixture(story3, %{position: 0})

      sentence3 =
        sentence_fixture(chapter3, %{
          position: 0,
          zh_text: "你是哪国人？",
          en_text: "Where are you from?"
        })

      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "known")

      {:ok, _} =
        Library.update_user_story_progress(user.id, story3.id, %{
          chapter_id: chapter3.id,
          sentence_id: sentence3.id,
          percent_complete: 50.0
        })

      post_sync = fn payload ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      # Two misses initially.
      first =
        post_sync.(%{
          "listeningMisses" => [
            %{
              "sentenceId" => 101_001,
              "missCount" => 1,
              "lastScore" => 50,
              "lastMissedAt" => "2026-12-23T20:00:00Z"
            },
            %{
              "sentenceId" => 301_001,
              "missCount" => 2,
              "lastScore" => 30,
              "lastMissedAt" => "2026-12-23T21:00:00Z"
            }
          ]
        })

      # Only 301_001 remains: 101_001 is deleted, 301_001 updated. The
      # destructive snapshot must carry the current baseRevision.
      body =
        post_sync.(%{
          "baseRevision" => first["revision"],
          "listeningMisses" => [
            %{
              "sentenceId" => 301_001,
              "missCount" => 5,
              "lastScore" => 25,
              "lastMissedAt" => "2026-12-23T22:00:00Z"
            },
            %{"sentenceId" => 999_999_999, "missCount" => 1}
          ]
        })

      assert Enum.map(body["serverState"]["listeningMisses"], & &1["sentenceId"]) == [301_001]
      assert hd(body["serverState"]["listeningMisses"])["missCount"] == 5

      assert Repo.get_by(LanguageApp.Library.UserListeningMiss,
               user_id: user.id,
               sentence_id: sentence1.id
             ) == nil

      assert Repo.get_by(LanguageApp.Library.UserListeningMiss,
               user_id: user.id,
               sentence_id: sentence3.id
             ).miss_count == 5

      # Absent word/story rows are preserved by the empty-list snapshot POST.
      empty =
        post_sync.(%{
          "baseRevision" => body["revision"],
          "wordProgress" => [],
          "storyProgress" => [],
          "listeningMisses" => []
        })

      assert empty["serverState"]["listeningMisses"] == []
      assert length(empty["serverState"]["wordProgress"]) == 1
      assert Enum.any?(empty["serverState"]["storyProgress"], &(&1["storyId"] == 3))
      assert Repo.aggregate(LanguageApp.Library.UserListeningMiss, :count, :id) == 0
    end

    test "persists custom offset story progress and validates chapter/sentence belonging", %{
      token: token
    } do
      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/sync-progress.svg"
        })

      chapter = chapter_fixture(custom, %{position: 0})
      sentence = sentence_fixture(chapter, %{position: 0})

      other_story =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-04.svg",
          title_zh: "今天几月几号？",
          hsk_level: 1
        })

      _other_chapter = chapter_fixture(other_story, %{position: 0})

      payload = %{
        "storyProgress" => [
          %{
            "storyId" => ContentIds.custom_story_id(custom.id),
            "chapterId" => ContentIds.custom_chapter_id(chapter.id),
            "sentenceId" => ContentIds.custom_sentence_id(sentence.id),
            "percentComplete" => 40.0,
            "lastReadAt" => "2026-12-23T20:00:00Z",
            "updatedAt" => "2026-12-23T20:00:00Z"
          },
          %{
            "storyId" => 4,
            "chapterId" => ContentIds.custom_chapter_id(chapter.id),
            "sentenceId" => 999_999_999,
            "percentComplete" => 10.0,
            "lastReadAt" => "2026-12-23T19:00:00Z",
            "updatedAt" => "2026-12-23T19:00:00Z"
          }
        ]
      }

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)

      rows = Map.new(body["serverState"]["storyProgress"], &{&1["storyId"], &1})

      custom_mobile_id = ContentIds.custom_story_id(custom.id)
      assert rows[custom_mobile_id]["chapterId"] == ContentIds.custom_chapter_id(chapter.id)
      assert rows[custom_mobile_id]["sentenceId"] == ContentIds.custom_sentence_id(sentence.id)
      assert rows[custom_mobile_id]["percentComplete"] == 40.0

      # Story 4 exists (manifest story 4 cover): mismatched chapter/sentence refs are nulled, row kept.
      assert rows[4]["chapterId"] == nil
      assert rows[4]["sentenceId"] == nil
      assert rows[4]["percentComplete"] == 10.0
    end

    test "syncs word progress round-trip for DB-only custom dictionary entries", %{
      user: user,
      token: token
    } do
      custom_entry =
        dictionary_entry_fixture(%{simplified: "未知词", pinyin: "wèizhīcí", hsk_level: 1})

      {:ok, _} = Vocabulary.mark_word(user.id, custom_entry.id, "known")
      custom_mobile_id = ContentIds.custom_dict_mobile_id(custom_entry.id)

      get_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      assert [%{"dictionaryEntryId" => ^custom_mobile_id, "status" => "known"}] =
               get_body["wordProgress"]

      post_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => custom_mobile_id,
              "status" => "needs_practice",
              "updatedAt" => "2030-01-01T00:00:00Z"
            }
          ],
          "storyProgress" => [],
          "listeningMisses" => []
        })
        |> json_response(200)

      assert post_body["applied"] == 1

      assert [%{"dictionaryEntryId" => ^custom_mobile_id, "status" => "needs_practice"}] =
               post_body["serverState"]["wordProgress"]

      updated =
        Repo.get_by(LanguageApp.Vocabulary.UserWordProgress,
          user_id: user.id,
          dictionary_entry_id: custom_entry.id
        )

      assert updated.status == "needs_practice"
    end

    test "queues a definition lookup for synced words missing definitions", %{
      user: user,
      token: token
    } do
      entry =
        dictionary_entry_fixture(%{
          simplified: "同步缺词",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      mobile_id = ContentIds.custom_dict_mobile_id(entry.id)

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => mobile_id,
              "status" => "learning",
              "updatedAt" => "2030-01-01T00:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert body["applied"] == 1
      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [entry.id]

      assert Repo.get_by(LanguageApp.Vocabulary.UserWordProgress,
               user_id: user.id,
               dictionary_entry_id: entry.id
             )
    end

    test "omitted or null listeningMisses preserves existing misses", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      {:ok, _miss} = ListeningMisses.record_result(user.id, sentence1.id, 40)

      for payload <- [
            %{"settings" => %{"autoScroll" => false}},
            %{"listeningMisses" => nil}
          ] do
        body =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/sync", payload)
          |> json_response(200)

        assert [%{"sentenceId" => 101_001}] = body["serverState"]["listeningMisses"]
      end

      assert Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "explicit empty snapshot clears only with a current non-legacy baseRevision", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      {:ok, _miss} = ListeningMisses.record_result(user.id, sentence1.id, 40)

      post_sync = fn payload ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      legacy = post_sync.(%{"baseRevision" => 0, "listeningMisses" => []})
      assert [%{"sentenceId" => 101_001}] = legacy["serverState"]["listeningMisses"]
      assert Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)

      current = legacy["revision"]
      cleared = post_sync.(%{"baseRevision" => current, "listeningMisses" => []})
      assert cleared["serverState"]["listeningMisses"] == []
      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
      assert cleared["revision"] > current
    end

    test "invalid resolved rows keep existing misses, unknown ids skip, and mixed rows apply correctly",
         %{
           user: user,
           token: token,
           sentence1: sentence1,
           chapter2: chapter2
         } do
      sentence2 =
        sentence_fixture(chapter2, %{
          position: 0,
          zh_text: "你饿吗？",
          en_text: "Are you hungry?"
        })

      {:ok, _} =
        ListeningMisses.record_result(user.id, sentence1.id, 40, now: ~U[2026-12-23 20:00:00Z])

      {:ok, _} =
        ListeningMisses.record_result(user.id, sentence2.id, 50, now: ~U[2026-12-23 20:00:00Z])

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      current = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "baseRevision" => current,
          "listeningMisses" => [
            %{
              "sentenceId" => 101_001,
              "missCount" => 0,
              "lastMissedAt" => "2026-12-23T23:00:00Z"
            },
            %{
              "sentenceId" => 201_001,
              "missCount" => 4,
              "lastScore" => 25,
              "lastMissedAt" => "2026-12-23T23:10:00Z"
            },
            %{"sentenceId" => 999_999_999, "missCount" => 1}
          ]
        })
        |> json_response(200)

      assert body["applied"] == 1

      misses =
        Map.new(body["serverState"]["listeningMisses"], &{&1["sentenceId"], &1})

      assert misses[101_001]["missCount"] == 1
      assert misses[101_001]["lastScore"] == 40
      assert misses[201_001]["missCount"] == 4
      assert misses[201_001]["lastScore"] == 25
      refute Map.has_key?(misses, 999_999_999)

      assert Repo.get_by!(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id).miss_count ==
               1

      assert Repo.get_by!(UserListeningMiss, user_id: user.id, sentence_id: sentence2.id).miss_count ==
               4
    end

    test "stale snapshots cannot restore cleared misses, revert newer grades, or delete newer state",
         %{
           user: user,
           token: token,
           sentence1: sentence1
         } do
      {:ok, _} =
        ListeningMisses.record_result(user.id, sentence1.id, 40, now: ~U[2026-12-23 10:00:00Z])

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      before_pass = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      {:ok, :cleared} =
        ListeningMisses.record_result(user.id, sentence1.id, 100, now: ~U[2026-12-23 12:00:00Z])

      post_sync = fn payload ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      restored =
        post_sync.(%{
          "baseRevision" => before_pass,
          "listeningMisses" => [
            %{
              "sentenceId" => 101_001,
              "missCount" => 9,
              "lastScore" => 10,
              "lastMissedAt" => "2026-12-23T10:00:00Z"
            }
          ]
        })

      assert restored["serverState"]["listeningMisses"] == []
      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)

      {:ok, _newer_miss} =
        ListeningMisses.record_result(user.id, sentence1.id, 30, now: ~U[2026-12-23 13:00:00Z])

      replayed =
        post_sync.(%{
          "baseRevision" => before_pass,
          "listeningMisses" => [
            %{
              "sentenceId" => 101_001,
              "missCount" => 99,
              "lastScore" => 5,
              "lastMissedAt" => "2026-12-23T10:00:00Z"
            }
          ]
        })

      assert [current] = replayed["serverState"]["listeningMisses"]
      assert current["missCount"] == 1
      assert current["lastScore"] == 30
      assert current["lastMissedAt"] == "2026-12-23T13:00:00Z"

      empty = post_sync.(%{"baseRevision" => before_pass, "listeningMisses" => []})
      assert [%{"sentenceId" => 101_001}] = empty["serverState"]["listeningMisses"]
      assert Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "revision stays monotonic after clearing all listening misses and repeated GET is stable",
         %{
           user: user,
           token: token,
           sentence1: sentence1
         } do
      {:ok, _} = ListeningMisses.record_result(user.id, sentence1.id, 40)

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      first = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      {:ok, :cleared} = ListeningMisses.record_result(user.id, sentence1.id, 100)
      assert Repo.aggregate(UserListeningMiss, :count, :id) == 0

      second = json_response(get(auth, "/api/v1/sync"), 200)["revision"]
      third = json_response(get(auth, "/api/v1/sync"), 200)["revision"]
      assert second > first
      assert third == second

      other = user_fixture()
      {other_token, _} = Accounts.generate_mobile_token(other)

      new_revision =
        build_conn()
        |> put_req_header("authorization", "Bearer #{other_token}")
        |> get("/api/v1/sync")
        |> json_response(200)
        |> Map.fetch!("revision")

      assert is_integer(new_revision) and new_revision >= 0
    end

    test "skips invalid percentComplete rows without rolling back valid sync updates", %{
      user: user,
      token: token,
      story1: story1,
      story2: story2,
      chapter1: chapter1,
      sentence1: sentence1
    } do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "settings" => %{"autoScroll" => false},
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "learning",
              "updatedAt" => "2026-12-23T23:00:00Z"
            }
          ],
          "storyProgress" => [
            %{
              "storyId" => 1,
              "chapterId" => 101,
              "sentenceId" => 101_001,
              "percentComplete" => 40.0,
              "lastReadAt" => "2026-12-23T20:00:00Z",
              "updatedAt" => "2026-12-23T20:00:00Z"
            },
            %{
              "storyId" => 2,
              "percentComplete" => nil,
              "updatedAt" => "2026-12-23T20:00:00Z"
            },
            %{
              "storyId" => 2,
              "percentComplete" => 101,
              "updatedAt" => "2026-12-23T20:00:00Z"
            },
            %{
              "storyId" => 2,
              "percentComplete" => "half",
              "updatedAt" => "2026-12-23T20:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert body["applied"] == 3
      assert body["serverState"]["settings"]["autoScroll"] == false
      assert length(body["serverState"]["wordProgress"]) == 1

      story_rows = body["serverState"]["storyProgress"]
      assert Enum.map(story_rows, & &1["storyId"]) == [1]
      assert hd(story_rows)["percentComplete"] == 40.0
      assert hd(story_rows)["chapterId"] == 101
      assert hd(story_rows)["sentenceId"] == 101_001

      story_row =
        Repo.get_by!(LanguageApp.Library.UserStoryProgress,
          user_id: user.id,
          story_id: story1.id
        )

      assert story_row.chapter_id == chapter1.id
      assert story_row.sentence_id == sentence1.id

      refute Repo.get_by(LanguageApp.Library.UserStoryProgress,
               user_id: user.id,
               story_id: story2.id
             )

      invalid_only =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "storyProgress" => [
            %{
              "storyId" => 2,
              "percentComplete" => nil,
              "updatedAt" => "2026-12-23T20:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert invalid_only["applied"] == 0

      refute Repo.get_by(LanguageApp.Library.UserStoryProgress,
               user_id: user.id,
               story_id: story2.id
             )
    end

    test "retains client updatedAt for LWW checks and serialization on word/story progress", %{
      user: user,
      token: token,
      entry_ni: entry_ni,
      entry_xie: entry_xie,
      story1: story1
    } do
      post_sync = fn payload ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      first =
        post_sync.(%{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "known",
              "updatedAt" => "2026-12-23T10:01:00Z"
            }
          ],
          "storyProgress" => [
            %{
              "storyId" => 1,
              "chapterId" => 101,
              "sentenceId" => 101_001,
              "percentComplete" => 60.0,
              "lastReadAt" => "2026-12-23T10:01:00Z",
              "updatedAt" => "2026-12-23T10:01:00Z"
            }
          ]
        })

      assert first["applied"] == 2
      assert hd(first["serverState"]["wordProgress"])["updatedAt"] == "2026-12-23T10:01:00Z"
      assert hd(first["serverState"]["storyProgress"])["updatedAt"] == "2026-12-23T10:01:00Z"

      db_word =
        Repo.get_by!(LanguageApp.Vocabulary.UserWordProgress,
          user_id: user.id,
          dictionary_entry_id: entry_ni.id
        )

      assert db_word.client_updated_at == ~U[2026-12-23 10:01:00Z]

      db_story =
        Repo.get_by!(LanguageApp.Library.UserStoryProgress,
          user_id: user.id,
          story_id: story1.id
        )

      assert db_story.client_updated_at == ~U[2026-12-23 10:01:00Z]
      refute DateTime.compare(db_story.updated_at, ~U[2026-12-23 10:01:00Z]) == :eq

      older =
        post_sync.(%{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "saved",
              "updatedAt" => "2026-12-23T10:00:00Z"
            }
          ],
          "storyProgress" => [
            %{
              "storyId" => 1,
              "percentComplete" => 10.0,
              "lastReadAt" => "2026-12-23T10:00:00Z",
              "updatedAt" => "2026-12-23T10:00:00Z"
            }
          ]
        })

      assert older["applied"] == 0
      assert hd(older["serverState"]["wordProgress"])["status"] == "known"
      assert hd(older["serverState"]["storyProgress"])["percentComplete"] == 60.0
      assert hd(older["serverState"]["wordProgress"])["updatedAt"] == "2026-12-23T10:01:00Z"

      newer =
        post_sync.(%{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "needs_practice",
              "updatedAt" => "2026-12-23T10:02:00Z"
            }
          ],
          "storyProgress" => [
            %{
              "storyId" => 1,
              "percentComplete" => 80.0,
              "lastReadAt" => "2026-12-23T10:02:00Z",
              "updatedAt" => "2026-12-23T10:02:00Z"
            }
          ]
        })

      assert newer["applied"] == 2
      assert hd(newer["serverState"]["wordProgress"])["status"] == "needs_practice"
      assert hd(newer["serverState"]["wordProgress"])["updatedAt"] == "2026-12-23T10:02:00Z"
      assert hd(newer["serverState"]["storyProgress"])["percentComplete"] == 80.0
      assert hd(newer["serverState"]["storyProgress"])["updatedAt"] == "2026-12-23T10:02:00Z"

      # Legacy rows without a client timestamp serialize the server updated_at.
      {:ok, legacy_progress} = Vocabulary.mark_word(user.id, entry_xie.id, "known")

      get_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/sync")
        |> json_response(200)

      legacy_word = Enum.find(get_body["wordProgress"], &(&1["dictionaryEntryId"] == 410))

      assert legacy_word["updatedAt"] ==
               LanguageAppWeb.MobileJSON.iso8601(legacy_progress.updated_at)
    end

    test "authorized nonempty snapshot with only unresolved sentence ids preserves the queue", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      {:ok, _miss} = ListeningMisses.record_result(user.id, sentence1.id, 40)

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      current = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "baseRevision" => current,
          "listeningMisses" => [
            %{
              "sentenceId" => 999_999_999,
              "missCount" => 2,
              "lastMissedAt" => "2026-12-23T20:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert body["applied"] == 0
      assert [%{"sentenceId" => 101_001}] = body["serverState"]["listeningMisses"]
      assert Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "timestamp-less listening misses are rejected and cannot restore after clear-all", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      {:ok, _miss} = ListeningMisses.record_result(user.id, sentence1.id, 40)

      post_sync = fn payload ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", payload)
        |> json_response(200)
      end

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")
      current = json_response(get(auth, "/api/v1/sync"), 200)["revision"]

      cleared = post_sync.(%{"baseRevision" => current, "listeningMisses" => []})
      assert cleared["serverState"]["listeningMisses"] == []

      restored =
        post_sync.(%{
          "baseRevision" => cleared["revision"],
          "listeningMisses" => [%{"sentenceId" => 101_001, "missCount" => 1}]
        })

      assert restored["applied"] == 0
      assert restored["serverState"]["listeningMisses"] == []
      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "non-sync writes clear stale client timestamps so older mobile updates are rejected", %{
      user: user,
      token: token,
      entry_ni: entry_ni,
      story1: story1,
      chapter1: chapter1,
      sentence1: sentence1
    } do
      first =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "known",
              "updatedAt" => "2020-01-01T10:00:00Z"
            }
          ],
          "storyProgress" => [
            %{
              "storyId" => 1,
              "chapterId" => 101,
              "sentenceId" => 101_001,
              "percentComplete" => 20.0,
              "lastReadAt" => "2020-01-01T10:00:00Z",
              "updatedAt" => "2020-01-01T10:00:00Z"
            }
          ]
        })
        |> json_response(200)

      assert first["applied"] == 2

      # Browser/non-sync writes must take timestamp ownership back from the
      # old mobile client timestamp.
      {:ok, _} = Vocabulary.mark_word(user.id, entry_ni.id, "saved")

      {:ok, _} =
        Library.update_user_story_progress(user.id, story1.id, %{
          chapter_id: chapter1.id,
          sentence_id: sentence1.id,
          percent_complete: 50.0
        })

      db_word =
        Repo.get_by!(LanguageApp.Vocabulary.UserWordProgress,
          user_id: user.id,
          dictionary_entry_id: entry_ni.id
        )

      assert db_word.client_updated_at == nil

      db_story =
        Repo.get_by!(LanguageApp.Library.UserStoryProgress,
          user_id: user.id,
          story_id: story1.id
        )

      assert db_story.client_updated_at == nil

      older =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{
          "wordProgress" => [
            %{
              "dictionaryEntryId" => 271,
              "status" => "needs_practice",
              "updatedAt" => "2020-01-01T10:30:00Z"
            }
          ],
          "storyProgress" => [
            %{
              "storyId" => 1,
              "percentComplete" => 90.0,
              "updatedAt" => "2020-01-01T10:30:00Z"
            }
          ]
        })
        |> json_response(200)

      assert older["applied"] == 0
      assert [%{"status" => "saved"}] = older["serverState"]["wordProgress"]
      assert [%{"percentComplete" => 50.0}] = older["serverState"]["storyProgress"]
    end

    test "returns 422 validation_error for malformed payloads without writing", %{
      token: token
    } do
      invalid_type =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/sync", %{"wordProgress" => "not-a-list", "settings" => []})

      assert invalid_type.status == 422
      body = json_response(invalid_type, 422)
      assert body["error"]["code"] == "validation_error"
      assert body["error"]["fields"]["wordProgress"] == ["must be a list"]
      assert body["error"]["fields"]["settings"] == ["must be an object"]
      assert Repo.aggregate(LanguageApp.Vocabulary.UserWordProgress, :count, :id) == 0

      raw_array =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> post("/api/v1/sync", "[1,2,3]")

      assert raw_array.status == 422
      assert json_response(raw_array, 422)["error"]["code"] == "validation_error"
    end

    test "requires authentication" do
      conn = post(build_conn(), "/api/v1/sync", %{})
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end
  end
end
