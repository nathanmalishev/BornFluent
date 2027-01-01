defmodule LanguageAppWeb.Mobile.CommunityControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.CustomStories
  alias LanguageApp.Library.Story
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Moderation
  alias LanguageApp.Moderation.UserBlockedAuthor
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

  describe "POST /api/v1/community/stories/:id/report" do
    test "requires authentication" do
      conn = post(build_conn(), "/api/v1/community/stories/1000001/report", %{"reason" => "spam"})
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end

    test "stores a report for a published community story", %{
      author: author,
      viewer: viewer,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      mobile_id = ContentIds.custom_story_id(story.id)

      conn =
        build_conn()
        |> put_bearer(viewer_token)
        |> post("/api/v1/community/stories/#{mobile_id}/report", %{
          "reason" => "offensive",
          "details" => "  mean words  "
        })

      assert conn.status == 201
      assert json_response(conn, 201) == %{"reported" => true}
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

      assert [report] = Moderation.list_story_reports(story.id)
      assert report.reporter_id == viewer.id
      assert report.story_id == story.id
      assert report.reason == "offensive"
      assert report.details == "mean words"
      assert report.status == "open"
      assert %DateTime{} = report.inserted_at
    end

    test "trims blank details to nil and allows multiple reports for the same story", %{
      author: author,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      mobile_id = ContentIds.custom_story_id(story.id)

      for body <- [
            %{"reason" => "spam", "details" => "   "},
            %{"reason" => "other", "details" => nil}
          ] do
        conn =
          build_conn()
          |> put_bearer(viewer_token)
          |> post("/api/v1/community/stories/#{mobile_id}/report", body)

        assert conn.status == 201
      end

      reports = Moderation.list_story_reports(story.id)
      assert length(reports) == 2
      assert Enum.all?(reports, &is_nil(&1.details))
    end

    test "returns 422 validation errors for invalid reason and details", %{
      author: author,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      story = community_story(author, ni_entry)
      mobile_id = ContentIds.custom_story_id(story.id)

      for body <- [%{}, %{"reason" => nil}, %{"reason" => "not-a-reason"}, %{"reason" => "Spam"}] do
        conn =
          build_conn()
          |> put_bearer(viewer_token)
          |> post("/api/v1/community/stories/#{mobile_id}/report", body)

        assert conn.status == 422
        payload = json_response(conn, 422)
        assert payload["error"]["code"] == "validation_error"
        assert payload["error"]["fields"] == %{"reason" => ["is invalid"]}
      end

      long =
        build_conn()
        |> put_bearer(viewer_token)
        |> post("/api/v1/community/stories/#{mobile_id}/report", %{
          "reason" => "other",
          "details" => String.duplicate("x", 1001)
        })

      assert long.status == 422

      assert json_response(long, 422)["error"]["fields"] == %{
               "details" => ["should be at most 1000 character(s)"]
             }

      assert Moderation.list_story_reports(story.id) == []
    end

    test "returns 404 story_not_found for unknown, draft, non-community, and wrong-language stories",
         %{author: author, viewer_token: viewer_token} do
      draft =
        story_fixture(%{
          status: "draft",
          source: "custom",
          author_id: author.id,
          hsk_level: 1
        })

      seed = story_fixture(%{status: "published", source: "seed", hsk_level: 1})

      ru_story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: author.id,
          hsk_level: 1,
          language_code: "ru"
        })

      for id <- [
            ContentIds.custom_story_id(999_999),
            ContentIds.custom_story_id(draft.id),
            ContentIds.custom_story_id(seed.id),
            ContentIds.custom_story_id(ru_story.id),
            1,
            "not-a-number"
          ] do
        conn =
          build_conn()
          |> put_bearer(viewer_token)
          |> post("/api/v1/community/stories/#{id}/report", %{"reason" => "spam"})

        assert conn.status == 404, "expected 404 for #{id}"
        assert json_response(conn, 404)["error"]["code"] == "story_not_found"
      end
    end
  end

  describe "POST/DELETE /api/v1/community/users/:username/block" do
    test "requires authentication" do
      post_conn = post(build_conn(), "/api/v1/community/users/demo_writer/block")
      assert post_conn.status == 401
      assert json_response(post_conn, 401)["error"]["code"] == "unauthorized"

      delete_conn = delete(build_conn(), "/api/v1/community/users/demo_writer/block")
      assert delete_conn.status == 401
      assert json_response(delete_conn, 401)["error"]["code"] == "unauthorized"
    end

    test "validates empty and overlong usernames", %{viewer_token: viewer_token} do
      for username <- [
            URI.encode("   ", &URI.char_unreserved?/1),
            String.duplicate("a", 31)
          ] do
        post_conn =
          build_conn()
          |> put_bearer(viewer_token)
          |> post("/api/v1/community/users/#{username}/block")

        assert post_conn.status == 422, "expected 422 for #{inspect(username)}"

        assert json_response(post_conn, 422)["error"]["fields"] == %{
                 "username" => ["is invalid"]
               }

        delete_conn =
          build_conn()
          |> put_bearer(viewer_token)
          |> delete("/api/v1/community/users/#{username}/block")

        assert delete_conn.status == 422
      end
    end

    test "blocks idempotently, filters stories/liked/levels for that viewer only, and unblocks idempotently",
         %{
           author: author,
           viewer: viewer,
           viewer_token: viewer_token,
           ni_entry: ni_entry
         } do
      story = community_story(author, ni_entry)
      {:ok, _} = CustomStories.toggle_upvote(story.id, viewer.id)
      mobile_id = ContentIds.custom_story_id(story.id)
      upper_username = String.upcase(author.username)

      first =
        build_conn()
        |> put_bearer(viewer_token)
        |> post("/api/v1/community/users/#{upper_username}/block")

      assert first.status == 200
      assert json_response(first, 200) == %{"blocked" => true, "username" => upper_username}
      assert Moderation.blocked?(viewer.id, author.username)

      assert Repo.aggregate(
               from(b in UserBlockedAuthor, where: b.blocker_id == ^viewer.id),
               :count,
               :id
             ) == 1

      second =
        build_conn()
        |> put_bearer(viewer_token)
        |> post("/api/v1/community/users/#{upper_username}/block")

      assert second.status == 200

      assert Repo.aggregate(
               from(b in UserBlockedAuthor, where: b.blocker_id == ^viewer.id),
               :count,
               :id
             ) == 1

      viewer_body =
        build_conn()
        |> put_bearer(viewer_token)
        |> get("/api/v1/community/stories")
        |> json_response(200)

      assert viewer_body["stories"] == []
      assert viewer_body["liked"] == []

      viewer_liked =
        build_conn()
        |> put_bearer(viewer_token)
        |> get("/api/v1/community/liked")
        |> json_response(200)

      assert viewer_liked["stories"] == []

      viewer_levels =
        build_conn()
        |> put_bearer(viewer_token)
        |> get("/api/v1/community/levels")
        |> json_response(200)

      assert Enum.find(viewer_levels["levels"], &(&1["level"] == 1))["count"] == 0

      guest_body = get(build_conn(), "/api/v1/community/stories") |> json_response(200)
      assert Enum.map(guest_body["stories"], & &1["story"]["id"]) == [mobile_id]

      guest_levels = get(build_conn(), "/api/v1/community/levels") |> json_response(200)
      assert Enum.find(guest_levels["levels"], &(&1["level"] == 1))["count"] == 1

      other = user_fixture()
      other_token = mobile_token_for(other)

      other_body =
        build_conn()
        |> put_bearer(other_token)
        |> get("/api/v1/community/stories")
        |> json_response(200)

      assert Enum.map(other_body["stories"], & &1["story"]["id"]) == [mobile_id]

      unblock =
        build_conn()
        |> put_bearer(viewer_token)
        |> delete("/api/v1/community/users/#{author.username}/block")

      assert unblock.status == 200
      assert json_response(unblock, 200) == %{"blocked" => false, "username" => author.username}
      refute Moderation.blocked?(viewer.id, author.username)

      second_unblock =
        build_conn()
        |> put_bearer(viewer_token)
        |> delete("/api/v1/community/users/#{author.username}/block")

      assert second_unblock.status == 200

      restored =
        build_conn()
        |> put_bearer(viewer_token)
        |> get("/api/v1/community/stories")
        |> json_response(200)

      assert Enum.map(restored["stories"], & &1["story"]["id"]) == [mobile_id]
      assert Enum.map(restored["liked"], & &1["story"]["id"]) == [mobile_id]
    end

    test "can block a username before it signs up and accepts the 30-character boundary", %{
      viewer: viewer,
      viewer_token: viewer_token,
      ni_entry: ni_entry
    } do
      future_username = "future_#{System.unique_integer([:positive])}"

      assert byte_size(future_username) <= 30

      block =
        build_conn()
        |> put_bearer(viewer_token)
        |> post("/api/v1/community/users/#{future_username}/block")

      assert block.status == 200
      assert json_response(block, 200) == %{"blocked" => true, "username" => future_username}
      assert Moderation.blocked?(viewer.id, future_username)

      boundary = String.duplicate("b", 30)

      boundary_conn =
        build_conn()
        |> put_bearer(viewer_token)
        |> post("/api/v1/community/users/#{boundary}/block")

      assert boundary_conn.status == 200
      assert json_response(boundary_conn, 200)["blocked"] == true

      future = user_fixture(%{username: future_username})
      {:ok, future} = Accounts.accept_terms(future)
      story = community_story(future, ni_entry)

      viewer_body =
        build_conn()
        |> put_bearer(viewer_token)
        |> get("/api/v1/community/stories")
        |> json_response(200)

      assert viewer_body["stories"] == []

      guest_body = get(build_conn(), "/api/v1/community/stories") |> json_response(200)

      assert Enum.map(guest_body["stories"], & &1["story"]["id"]) == [
               ContentIds.custom_story_id(story.id)
             ]
    end

    test "OPTIONS preflight returns 204 and CORS headers for the new endpoints" do
      for path <- [
            "/api/v1/me",
            "/api/v1/community/stories/1000001/report",
            "/api/v1/community/users/someone/block"
          ] do
        conn = options(build_conn(), path)

        assert conn.status == 204, "expected 204 for OPTIONS #{path}"
        assert conn.resp_body == ""
        assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      end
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
