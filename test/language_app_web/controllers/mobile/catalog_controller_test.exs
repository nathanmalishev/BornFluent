defmodule LanguageAppWeb.Mobile.CatalogControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.MobileAPI.CatalogCache

  describe "GET /api/v1/catalog" do
    setup do
      entry =
        dictionary_entry_fixture(%{
          simplified: "你",
          pinyin: "nǐ",
          definitions: ["you"],
          hsk_level: 1
        })

      story1 =
        story_fixture(%{
          title_zh: "你好！",
          title_en: "Hello!",
          description: "Greeting",
          hsk_level: 1,
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-01.svg",
          cast: %{
            "characters" => ["思齐", "雪丽"],
            "voices" => %{"narrator" => "zh-CN-XiaohanNeural"}
          }
        })

      chapter1 =
        chapter_fixture(story1, %{
          position: 0,
          title_zh: "你好！",
          title_en: "Hello!",
          audio_url: "seed/audio/authored-hsk1-01/chapter-1.mp3",
          audio_duration_ms: 36_144
        })

      sentence1 =
        sentence_fixture(chapter1, %{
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

      token_fixture(sentence1, %{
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

      token_fixture(sentence1, %{
        position: 1,
        surface: "好",
        pinyin: "hǎo",
        hsk_level: 1,
        char_start: 1,
        char_end: 2,
        start_ms: 450,
        end_ms: 700
      })

      # Create story 2 first to prove output is manifest-ordered, not DB order.
      story2 =
        story_fixture(%{
          title_zh: "你饿吗？",
          title_en: "Are You Hungry?",
          description: "Food",
          hsk_level: 1,
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-02.svg"
        })

      chapter2 =
        chapter_fixture(story2, %{
          position: 0,
          audio_url: "seed/audio/authored-hsk1-02/chapter-1.mp3"
        })

      sentence_fixture(chapter2, %{
        position: 0,
        zh_text: "你饿吗？",
        pinyin: "Nǐ è ma?",
        en_text: "Are you hungry?"
      })

      %{story1: story1, story2: story2}
    end

    test "returns published official stories in manifest order with complete trees" do
      conn = %{build_conn() | scheme: :http, host: "localhost", port: 4010}
      conn = get(conn, "/api/v1/catalog")

      assert conn.status == 200
      assert get_resp_header(conn, "cache-control") == ["public, max-age=300"]
      assert [etag] = get_resp_header(conn, "etag")
      assert etag =~ ~r/^"[0-9a-f]{16}"$/

      body = json_response(conn, 200)
      assert is_binary(body["version"]) and body["version"] != ""
      assert etag == ~s("#{body["version"]}")

      assert [story1, story2] = body["stories"]
      assert story1["id"] == 1
      assert story1["slug"] == "authored-hsk1-01"
      assert story1["titleZh"] == "你好！"
      assert story1["titleEn"] == "Hello!"
      assert story1["description"] == "Greeting"
      assert story1["hskLevel"] == 1
      assert story1["source"] == "seed"
      assert story1["status"] == "published"
      assert story1["publishedAt"] =~ ~r/^\d{4}-\d{2}-\d{2}T/
      assert story1["cast"]["characters"] == ["思齐", "雪丽"]
      assert story1["coverKey"] == "seed/covers/authored-hsk1-01.svg"

      assert story1["coverUrl"] ==
               "http://localhost:4010/api/v1/media/seed/covers/authored-hsk1-01.svg"

      assert [chapter] = story1["chapters"]
      assert chapter["id"] == 101
      assert chapter["position"] == 0
      assert chapter["titleZh"] == "你好！"
      assert chapter["titleEn"] == "Hello!"
      assert chapter["audioKey"] == "seed/audio/authored-hsk1-01/chapter-1.mp3"
      assert chapter["audioDurationMs"] == 36_144

      assert [sentence] = chapter["sentences"]
      assert sentence["id"] == 101_001
      assert sentence["position"] == 0
      assert sentence["zhText"] == "你好！"
      assert sentence["pinyin"] == "Nǐ hǎo!"
      assert sentence["enText"] == "Hello!"
      assert sentence["speaker"] == "思齐"
      assert sentence["audioKey"] == "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3"

      assert sentence["englishAudioKey"] ==
               "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3"

      assert sentence["audioStartMs"] == 0
      assert sentence["audioEndMs"] == 1872

      [token1, token2] = sentence["tokens"]

      assert Map.keys(token1) |> Enum.sort() ==
               Enum.sort([
                 "position",
                 "surface",
                 "pinyin",
                 "hskLevel",
                 "charStart",
                 "charEnd",
                 "startMs",
                 "endMs",
                 "dictionaryEntryId"
               ])

      assert token1["dictionaryEntryId"] == 271
      assert token2["dictionaryEntryId"] == nil

      assert story2["id"] == 2
      assert story2["slug"] == "authored-hsk1-02"
      assert hd(story2["chapters"])["id"] == 201
      assert hd(hd(story2["chapters"])["sentences"])["id"] == 201_001
    end

    test "excludes drafts, custom, and non-manifest stories" do
      story3 =
        story_fixture(%{
          title_zh: "你是哪国人？",
          hsk_level: 1,
          status: "draft",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-03.svg"
        })

      chapter3 = chapter_fixture(story3, %{position: 0})
      sentence_fixture(chapter3, %{position: 0})

      story4 =
        story_fixture(%{
          title_zh: "今天几月几号？",
          hsk_level: 1,
          status: "published",
          source: "generated",
          cover_image_url: "seed/covers/authored-hsk1-04.svg"
        })

      _ = chapter_fixture(story4, %{position: 0})

      custom =
        story_fixture(%{
          title_zh: "Custom",
          hsk_level: 1,
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/x.svg"
        })

      _ = chapter_fixture(custom, %{position: 0})

      conn = get(build_conn(), "/api/v1/catalog")
      body = json_response(conn, 200)
      assert Enum.map(body["stories"], & &1["id"]) == [1, 2]
    end

    test "supports ETag round-trip with 304 and weak ETags", %{} do
      conn = get(build_conn(), "/api/v1/catalog")
      [etag] = get_resp_header(conn, "etag")

      conn = build_conn()

      not_modified =
        conn
        |> put_req_header("if-none-match", etag)
        |> get("/api/v1/catalog")

      assert not_modified.status == 304
      assert not_modified.resp_body == ""
      assert get_resp_header(not_modified, "etag") == [etag]
      assert get_resp_header(not_modified, "cache-control") == ["public, max-age=300"]

      weak =
        conn
        |> put_req_header("if-none-match", "W/#{etag}")
        |> get("/api/v1/catalog")

      assert weak.status == 304

      mismatch =
        conn
        |> put_req_header("if-none-match", ~s("other"))
        |> get("/api/v1/catalog")

      assert mismatch.status == 200
    end

    test "supports HEAD with no body" do
      conn = head(build_conn(), "/api/v1/catalog")
      assert conn.status == 200
      assert conn.resp_body in ["", nil]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=300"]
      assert get_resp_header(conn, "etag") |> length() == 1
    end

    test "ignores unknown query params" do
      conn = get(build_conn(), "/api/v1/catalog?foo=bar&level=3")
      assert conn.status == 200
      assert length(json_response(conn, 200)["stories"]) == 2
    end

    test "caches serialized payload and rebuilds on DB changes or reset" do
      CatalogCache.reset()
      conn = get(build_conn(), "/api/v1/catalog")
      body1 = json_response(conn, 200)
      assert CatalogCache.catalog_build_count() == 1

      conn2 = get(build_conn(), "/api/v1/catalog")
      body2 = json_response(conn2, 200)
      assert CatalogCache.catalog_build_count() == 1
      assert body1 == body2

      story =
        LanguageApp.Repo.get_by(
          LanguageApp.Library.Story,
          cover_image_url: "seed/covers/authored-hsk1-01.svg"
        )

      future = DateTime.add(story.updated_at, 10, :second)

      LanguageApp.Repo.update_all(
        from(s in LanguageApp.Library.Story, where: s.id == ^story.id),
        set: [title_zh: "改了标题", updated_at: future]
      )

      conn3 = get(build_conn(), "/api/v1/catalog")
      body3 = json_response(conn3, 200)
      assert CatalogCache.catalog_build_count() == 2
      assert hd(body3["stories"])["titleZh"] == "改了标题"
      assert hd(body3["stories"])["id"] == 1

      CatalogCache.reset()
      assert CatalogCache.catalog_build_count() == 0
      conn4 = get(build_conn(), "/api/v1/catalog")
      assert conn4.status == 200
      assert CatalogCache.catalog_build_count() == 1
    end

    test "invalidates catalog cache when an existing token field is updated" do
      CatalogCache.reset()
      conn1 = get(build_conn(), "/api/v1/catalog")
      body1 = json_response(conn1, 200)
      [etag1] = get_resp_header(conn1, "etag")
      assert hd(hd(hd(hd(body1["stories"])["chapters"])["sentences"])["tokens"])["startMs"] == 50

      token =
        LanguageApp.Repo.one(
          from t in LanguageApp.Library.Token,
            join: s in LanguageApp.Library.Sentence,
            on: s.id == t.sentence_id,
            where: s.zh_text == "你好！" and t.position == 0,
            limit: 1
        )

      assert {:ok, _updated} = LanguageApp.Library.update_token(token, %{start_ms: 777})

      conn2 =
        build_conn()
        |> put_req_header("if-none-match", etag1)
        |> get("/api/v1/catalog")

      assert conn2.status == 200
      [etag2] = get_resp_header(conn2, "etag")
      assert etag2 != etag1

      token_payload =
        conn2
        |> json_response(200)
        |> get_in([
          "stories",
          Access.at(0),
          "chapters",
          Access.at(0),
          "sentences",
          Access.at(0),
          "tokens",
          Access.at(0)
        ])

      assert token_payload["startMs"] == 777
    end

    test "dictionary updates do not invalidate the cached catalog payload" do
      CatalogCache.reset()
      assert get(build_conn(), "/api/v1/catalog").status == 200
      assert CatalogCache.catalog_build_count() == 1

      story =
        LanguageApp.Repo.get_by(
          LanguageApp.Library.Story,
          cover_image_url: "seed/covers/authored-hsk1-01.svg"
        )

      future = DateTime.add(story.updated_at, 10, :second)

      LanguageApp.Repo.update_all(
        from(s in LanguageApp.Library.Story, where: s.id == ^story.id),
        set: [title_zh: "改了标题", updated_at: future]
      )

      assert get(build_conn(), "/api/v1/catalog").status == 200
      assert CatalogCache.catalog_build_count() == 2

      custom =
        dictionary_entry_fixture(%{
          simplified: "目录缓存词",
          pinyin: "mùlùhuǎncúncí",
          definitions: ["catalog cache word"],
          hsk_level: 1
        })

      {:ok, _updated} =
        LanguageApp.Vocabulary.update_dictionary_entry(custom, %{definitions: ["changed"]})

      assert get(build_conn(), "/api/v1/catalog").status == 200
      assert CatalogCache.catalog_build_count() == 2
    end
  end

  describe "GET /api/v1/dictionary" do
    test "returns 11,008 file-order entries with mobile IDs and audio keys" do
      conn = get(build_conn(), "/api/v1/dictionary")

      assert conn.status == 200
      assert get_resp_header(conn, "cache-control") == ["public, max-age=300"]
      assert [etag] = get_resp_header(conn, "etag")

      body = json_response(conn, 200)
      assert is_binary(body["version"]) and body["version"] != ""
      assert etag == ~s("#{body["version"]}")
      assert length(body["entries"]) == 11_008

      first = hd(body["entries"])
      assert first["audioKey"] =~ ~r/^seed\/audio\/words\/[0-9a-f]{24}\.mp3$/

      assert Map.keys(first) |> Enum.sort() ==
               Enum.sort([
                 "id",
                 "simplified",
                 "traditional",
                 "pinyin",
                 "definitions",
                 "hskLevel",
                 "pos",
                 "frequencyRank",
                 "audioKey"
               ])

      ni = Enum.find(body["entries"], &(&1["id"] == 271))
      assert ni["simplified"] == "你"
      assert ni["pinyin"] == "nǐ"
      assert ni["hskLevel"] == 1
      assert ni["audioKey"] == "seed/audio/words/f3210ff9d7741c43e85747bd.mp3"
      assert is_list(ni["definitions"])

      xiexie = Enum.find(body["entries"], &(&1["id"] == 410))
      assert xiexie["simplified"] == "谢谢"
    end

    test "supports ETag 304 and ignores query params" do
      conn = get(build_conn(), "/api/v1/dictionary?x=1")
      [etag] = get_resp_header(conn, "etag")

      not_modified =
        build_conn()
        |> put_req_header("if-none-match", etag)
        |> get("/api/v1/dictionary")

      assert not_modified.status == 304
      assert not_modified.resp_body == ""
    end

    test "supports HEAD" do
      conn = head(build_conn(), "/api/v1/dictionary")
      assert conn.status == 200
      assert conn.resp_body in ["", nil]
    end

    test "caches the serialized payload" do
      CatalogCache.reset()
      assert get(build_conn(), "/api/v1/dictionary").status == 200
      assert CatalogCache.dictionary_build_count() == 1
      assert get(build_conn(), "/api/v1/dictionary").status == 200
      assert CatalogCache.dictionary_build_count() == 1
    end

    test "includes DB-only custom dictionary entries and refreshes when they change" do
      CatalogCache.reset()
      conn1 = get(build_conn(), "/api/v1/dictionary")
      body1 = json_response(conn1, 200)
      [etag1] = get_resp_header(conn1, "etag")
      assert length(body1["entries"]) == 11_008

      custom =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        })

      custom_mobile_id = LanguageApp.MobileAPI.ContentIds.custom_dict_mobile_id(custom.id)

      conn2 =
        build_conn()
        |> put_req_header("if-none-match", etag1)
        |> get("/api/v1/dictionary")

      assert conn2.status == 200
      [etag2] = get_resp_header(conn2, "etag")
      assert etag2 != etag1
      body2 = json_response(conn2, 200)

      custom_payload = Enum.find(body2["entries"], &(&1["id"] == custom_mobile_id))
      assert custom_payload["simplified"] == "你好"
      assert custom_payload["definitions"] == ["hello"]
      assert custom_payload["audioKey"] == nil

      {:ok, _updated} =
        LanguageApp.Vocabulary.update_dictionary_entry(custom, %{
          definitions: ["hi"],
          audio_url: "audio/words/custom.mp3"
        })

      conn3 =
        build_conn()
        |> put_req_header("if-none-match", etag2)
        |> get("/api/v1/dictionary")

      assert conn3.status == 200
      [etag3] = get_resp_header(conn3, "etag")
      assert etag3 != etag2
      body3 = json_response(conn3, 200)

      updated_payload = Enum.find(body3["entries"], &(&1["id"] == custom_mobile_id))
      assert updated_payload["definitions"] == ["hi"]
      assert updated_payload["audioKey"] == "audio/words/custom.mp3"
    end

    test "audio_url updates keep the cached dictionary payload" do
      custom =
        dictionary_entry_fixture(%{
          simplified: "音频缓存词",
          pinyin: "yīnpínhuǎncúncí",
          definitions: ["audio cache word"],
          hsk_level: 1
        })

      CatalogCache.reset()
      conn1 = get(build_conn(), "/api/v1/dictionary")
      assert conn1.status == 200
      [etag1] = get_resp_header(conn1, "etag")
      assert CatalogCache.dictionary_build_count() == 1

      {:ok, updated} =
        LanguageApp.Vocabulary.update_dictionary_entry(custom, %{
          definitions: ["audio cache word", "updated"]
        })

      conn2 = get(build_conn(), "/api/v1/dictionary")
      assert conn2.status == 200
      [etag2] = get_resp_header(conn2, "etag")
      assert etag2 != etag1
      assert CatalogCache.dictionary_build_count() == 2

      {:ok, updated} =
        LanguageApp.Vocabulary.update_dictionary_entry(updated, %{
          audio_url: "seed/audio/words/audio-cache.mp3"
        })

      assert updated.audio_url == "seed/audio/words/audio-cache.mp3"

      conn3 =
        build_conn()
        |> put_req_header("if-none-match", etag2)
        |> get("/api/v1/dictionary")

      assert conn3.status == 304
      assert CatalogCache.dictionary_build_count() == 2
    end
  end
end
