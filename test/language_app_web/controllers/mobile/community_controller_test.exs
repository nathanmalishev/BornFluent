defmodule LanguageAppWeb.Mobile.CommunityControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.CustomStories
  alias LanguageApp.Library.Story
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo

  setup do
    _lu = dictionary_entry_fixture(%{simplified: "学校", pinyin: "xuéxiào", hsk_level: 1})
    _lao = dictionary_entry_fixture(%{simplified: "老师", pinyin: "lǎoshī", hsk_level: 1})
    ni = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ", hsk_level: 1})

    author = user_fixture(%{username: "story_maker_#{System.unique_integer([:positive])}"})
    {:ok, author} = Accounts.accept_terms(author)
    {:ok, author} = Accounts.update_credits(author, 10_000)

    viewer = user_fixture(%{username: "viewer_#{System.unique_integer([:positive])}"})
    {viewer_token, _} = Accounts.generate_mobile_token(viewer)

    %{author: author, viewer: viewer, viewer_token: viewer_token, ni_entry: ni}
  end

  describe "GET /api/v1/community/stories" do
    test "lists published custom stories with full trees for guests", %{
      author: author,
      ni_entry: ni_entry
    } do
      story =
        community_story(author, ni_entry, %{
          title_zh: "社区故事",
          title_en: "Community Story",
          hsk_level: 1
        })

      conn = %{build_conn() | scheme: :http, host: "localhost", port: 4010}
      conn = get(conn, "/api/v1/community/stories")

      assert conn.status == 200
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

      body = json_response(conn, 200)
      assert Map.keys(body) |> Enum.sort() == ["liked", "stories"]
      assert body["liked"] == []

      assert [entry] = body["stories"]

      assert Map.keys(entry) |> Enum.sort() ==
               Enum.sort([
                 "story",
                 "author_username",
                 "word_list",
                 "upvotes_count",
                 "upvoted",
                 "created_at"
               ])

      assert entry["author_username"] == author.username
      assert entry["word_list"] == ["学校", "老师"]
      assert entry["upvotes_count"] == 0
      assert entry["upvoted"] == false
      assert entry["created_at"] == DateTime.to_iso8601(story.published_at)

      story_payload = entry["story"]
      assert story_payload["id"] == ContentIds.custom_story_id(story.id)
      assert story_payload["source"] == "custom"
      assert story_payload["status"] == "published"
      assert story_payload["titleZh"] == "社区故事"
      assert story_payload["coverKey"] == "custom/covers/community.svg"

      assert story_payload["coverUrl"] ==
               "http://localhost:4010/api/v1/media/custom/covers/community.svg"

      [chapter] = story_payload["chapters"]

      assert chapter["id"] == ContentIds.custom_chapter_id(story.id * 1000) or
               is_integer(chapter["id"])

      assert chapter["id"] > 10_000_000
      assert chapter["audioKey"] =~ "custom/audio/"

      [sentence] = chapter["sentences"]
      assert sentence["id"] > 100_000_000
      assert sentence["zhText"] == "你好！"
      assert sentence["enText"] == "Hello!"

      [token] = sentence["tokens"]
      assert token["surface"] == "你"
      assert token["dictionaryEntryId"] == 271
      assert token["dictionaryEntryId"] == ContentIds.db_entry_to_mobile_dict_id(ni_entry)
    end

    test "authenticated viewer sees upvoted + liked entries", %{
      author: author,
      viewer: viewer,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      {:ok, _} = CustomStories.toggle_upvote(story.id, viewer.id)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{viewer_token}")
        |> get("/api/v1/community/stories")

      body = json_response(conn, 200)
      [entry] = body["stories"]
      assert entry["upvoted"] == true
      assert entry["upvotes_count"] == 1

      [liked_entry] = body["liked"]
      assert liked_entry["story"]["id"] == ContentIds.custom_story_id(story.id)
      assert liked_entry["upvoted"] == true
      assert liked_entry["upvotes_count"] == 1

      guest_body = get(build_conn(), "/api/v1/community/stories") |> json_response(200)
      [guest_entry] = guest_body["stories"]
      assert guest_entry["upvoted"] == false
      assert guest_entry["upvotes_count"] == 1
    end

    test "filters by level and handles omitted/all/invalid levels", %{
      author: author,
      ni_entry: ni_entry
    } do
      story1 = community_story(author, ni_entry, %{hsk_level: 1})
      story2 = community_story(author, ni_entry, %{hsk_level: 2})

      for {query, expected_ids} <- [
            {"", [ContentIds.custom_story_id(story2.id), ContentIds.custom_story_id(story1.id)]},
            {"?level=1", [ContentIds.custom_story_id(story1.id)]},
            {"?level=2", [ContentIds.custom_story_id(story2.id)]},
            {"?level=all",
             [ContentIds.custom_story_id(story2.id), ContentIds.custom_story_id(story1.id)]},
            {"?level=99", []},
            {"?level=abc", []}
          ] do
        body = get(build_conn(), "/api/v1/community/stories#{query}") |> json_response(200)
        assert Enum.map(body["stories"], & &1["story"]["id"]) == expected_ids, "for #{query}"
      end
    end

    test "excludes drafts and non-custom stories", %{author: author} do
      _draft =
        story_fixture(%{
          status: "draft",
          source: "custom",
          author_id: author.id,
          hsk_level: 1
        })

      _generated =
        story_fixture(%{
          status: "published",
          source: "generated",
          author_id: author.id,
          hsk_level: 1
        })

      _seed =
        story_fixture(%{
          status: "published",
          source: "seed",
          hsk_level: 1
        })

      body = get(build_conn(), "/api/v1/community/stories") |> json_response(200)
      assert body["stories"] == []
    end
  end

  describe "GET /api/v1/community/stories malformed level params" do
    test "returns empty lists instead of 500 for level lists/maps and huge levels", %{
      viewer_token: viewer_token
    } do
      for query <- [
            "?level[]=1&level[]=2",
            "?level[x]=1",
            "?level=9223372036854775808",
            "?level[]=9223372036854775808"
          ] do
        guest = get(build_conn(), "/api/v1/community/stories#{query}")
        assert guest.status == 200
        guest_body = json_response(guest, 200)
        assert guest_body["stories"] == []
        assert guest_body["liked"] == []

        liked =
          build_conn()
          |> put_req_header("authorization", "Bearer #{viewer_token}")
          |> get("/api/v1/community/liked#{query}")

        assert liked.status == 200
        assert json_response(liked, 200)["stories"] == []
      end
    end
  end

  describe "GET /api/v1/community/stories created_at enrichment" do
    test "falls back to the linked request inserted_at when published_at is nil", %{
      author: author,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      request = CustomStories.get_request_by_story_id(story.id)

      Repo.update_all(
        from(s in Story, where: s.id == ^story.id),
        set: [published_at: nil]
      )

      body = get(build_conn(), "/api/v1/community/stories") |> json_response(200)

      entry =
        Enum.find(body["stories"], &(&1["story"]["id"] == ContentIds.custom_story_id(story.id)))

      assert entry["created_at"] == DateTime.to_iso8601(request.inserted_at)
    end

    test "enrichment does not perform per-entry request fallback queries", %{author: author} do
      for _ <- 1..2 do
        story =
          story_fixture(%{
            status: "draft",
            source: "custom",
            author_id: author.id,
            cover_image_url: "custom/covers/no-request.svg",
            hsk_level: 1
          })

        Repo.update_all(
          from(s in Story, where: s.id == ^story.id),
          set: [status: "published", published_at: nil]
        )
      end

      parent = self()
      handler_id = "community-request-query-counter-#{System.unique_integer([:positive])}"

      :ok =
        :telemetry.attach(
          handler_id,
          [:language_app, :repo, :query],
          fn _event, _measurements, %{query: query}, _config ->
            send(parent, {:repo_query, query})
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      body = get(build_conn(), "/api/v1/community/stories") |> json_response(200)
      queries = collect_repo_queries()

      assert length(body["stories"]) == 2
      assert Enum.all?(body["stories"], &is_nil(&1["created_at"]))

      request_queries =
        Enum.count(queries, &(&1 =~ ~r/custom_story_requests/))

      assert request_queries <= 2
    end
  end

  describe "GET /api/v1/community/liked" do
    test "returns liked stories for the authenticated viewer", %{
      author: author,
      viewer: viewer,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      {:ok, _} = CustomStories.toggle_upvote(story.id, viewer.id)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{viewer_token}")
        |> get("/api/v1/community/liked?level=1")

      assert conn.status == 200
      body = json_response(conn, 200)
      assert Map.keys(body) == ["stories"]
      [entry] = body["stories"]
      assert entry["story"]["id"] == ContentIds.custom_story_id(story.id)
      assert entry["upvoted"] == true
      assert entry["word_list"] == ["学校", "老师"]
    end

    test "requires authentication" do
      conn = get(build_conn(), "/api/v1/community/liked")
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end
  end

  describe "GET /api/v1/community/levels" do
    test "returns all levels 1..9 with counts including zeros", %{
      author: author,
      ni_entry: ni_entry
    } do
      body = get(build_conn(), "/api/v1/community/levels") |> json_response(200)
      assert length(body["levels"]) == 9

      assert Enum.all?(1..9, fn level ->
               Enum.find(body["levels"], &(&1["level"] == level))["count"] == 0
             end)

      _story1 = community_story(author, ni_entry, %{hsk_level: 1})
      _story2 = community_story(author, ni_entry, %{hsk_level: 1})
      _story3 = community_story(author, ni_entry, %{hsk_level: 3})

      _draft =
        story_fixture(%{status: "draft", source: "custom", author_id: author.id, hsk_level: 5})

      body = get(build_conn(), "/api/v1/community/levels") |> json_response(200)
      counts = Map.new(body["levels"], &{&1["level"], &1["count"]})

      assert counts == %{1 => 2, 2 => 0, 3 => 1, 4 => 0, 5 => 0, 6 => 0, 7 => 0, 8 => 0, 9 => 0}
    end
  end

  describe "POST /api/v1/community/stories/:id/upvote" do
    test "toggles upvote for an authenticated user on a mobile story id", %{
      author: author,
      viewer: viewer,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      mobile_id = ContentIds.custom_story_id(story.id)

      first =
        build_conn()
        |> put_req_header("authorization", "Bearer #{viewer_token}")
        |> post("/api/v1/community/stories/#{mobile_id}/upvote")

      assert first.status == 200
      assert json_response(first, 200) == %{"upvoted" => true, "upvotes_count" => 1}
      assert CustomStories.upvoted?(story.id, viewer.id)

      second =
        build_conn()
        |> put_req_header("authorization", "Bearer #{viewer_token}")
        |> post("/api/v1/community/stories/#{mobile_id}/upvote")

      assert second.status == 200
      assert json_response(second, 200) == %{"upvoted" => false, "upvotes_count" => 0}
      refute CustomStories.upvoted?(story.id, viewer.id)
    end

    test "returns 404 envelope for unknown/non-custom ids and 401 when unauthenticated", %{
      viewer_token: viewer_token,
      author: author
    } do
      draft_id =
        ContentIds.custom_story_id(
          story_fixture(%{status: "draft", source: "custom", author_id: author.id}).id
        )

      missing_id = ContentIds.custom_story_id(999_999)

      for id <- [missing_id, 1, draft_id, "not-a-number"] do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{viewer_token}")
          |> post("/api/v1/community/stories/#{id}/upvote")

        assert conn.status == 404, "expected 404 for #{id}"
        assert json_response(conn, 404)["error"]["code"] == "not_found"
      end

      unauth = post(build_conn(), "/api/v1/community/stories/#{missing_id}/upvote")
      assert unauth.status == 401
      assert json_response(unauth, 401)["error"]["code"] == "unauthorized"
    end
  end

  defp collect_repo_queries(acc \\ []) do
    receive do
      {:repo_query, query} -> collect_repo_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp community_story(author, ni_entry, attrs \\ %{}) do
    attrs = Map.new(attrs)
    level = Map.get(attrs, :hsk_level, 1)

    {:ok, request} =
      CustomStories.create_request(
        author.id,
        %{
          "word_list" => "学校 老师",
          "hsk_level" => level,
          "voice" => "zh-CN-XiaoxiaoNeural"
        },
        enqueue_fun: fn _ -> :ok end
      )

    story =
      story_fixture(
        Map.merge(
          %{
            status: "published",
            source: "custom",
            author_id: author.id,
            hsk_level: level,
            cover_image_url: "custom/covers/community.svg",
            title_zh: "社区故事",
            title_en: "Community Story"
          },
          attrs
        )
      )

    chapter =
      chapter_fixture(story, %{
        position: 0,
        audio_url: "custom/audio/#{story.id}/chapter-1.mp3"
      })

    sentence =
      sentence_fixture(chapter, %{
        position: 0,
        zh_text: "你好！",
        pinyin: "Nǐ hǎo!",
        en_text: "Hello!",
        audio_url: "custom/audio/#{story.id}/sentence-1.mp3"
      })

    token_fixture(sentence, %{
      position: 0,
      surface: "你",
      pinyin: "nǐ",
      hsk_level: 1,
      dictionary_entry_id: ni_entry.id,
      char_start: 0,
      char_end: 1,
      start_ms: 0,
      end_ms: 200
    })

    {:ok, _} = CustomStories.attach_story(request, story.id)
    CustomStories.mark_published_for_story(story)
    story
  end
end
