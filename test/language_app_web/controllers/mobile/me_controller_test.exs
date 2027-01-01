defmodule LanguageAppWeb.Mobile.MeControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Accounts.UserToken
  alias LanguageApp.CustomStories
  alias LanguageApp.Library

  alias LanguageApp.Library.{
    Chapter,
    ListeningHistory,
    ListeningMisses,
    Sentence,
    Story,
    Token,
    UserListeningHistory,
    UserListeningMiss,
    UserListeningMissTombstone,
    UserStoryProgress
  }

  alias LanguageApp.MobileAPI.{ListeningClearWatermark, SyncRevision}
  alias LanguageApp.Moderation
  alias LanguageApp.Moderation.{UserBlockedAuthor, UserStoryReport}
  alias LanguageApp.Practice
  alias LanguageApp.Practice.{Attempt, SyllableResult}
  alias LanguageApp.Repo
  alias LanguageApp.Settings
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{Tag, TagTombstone, UserWordProgress, WordTag}

  describe "GET /api/v1/me" do
    test "returns user + default settings without writing a settings row" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []

      body = json_response(conn, 200)

      assert body["user"]["id"] == user.id
      assert body["user"]["username"] == user.username
      assert body["user"]["credits"] == 150
      assert Map.has_key?(body["user"], "termsAcceptedAt")
      assert Map.has_key?(body["user"], "createdAt")

      settings = body["settings"]

      assert settings == %{
               "pinyinMode" => "smart",
               "showEnglish" => false,
               "toneColors" => true,
               "theme" => "light",
               "fontSize" => "medium",
               "playbackSpeed" => 1.0,
               "autoScroll" => true,
               "continuousReading" => true,
               "flashcardMode" => "read",
               "shadowReading" => false,
               "shadowPauseSeconds" => 3.0,
               "repeatSentence" => false,
               "repeatPauseSeconds" => 3.0
             }

      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "reflects persisted settings overrides" do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{theme: "warm", show_english: true})
      {token, _} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      body = json_response(conn, 200)
      assert body["settings"]["theme"] == "warm"
      assert body["settings"]["showEnglish"] == true
    end

    test "requires a valid bearer token" do
      conn = get(build_conn(), "/api/v1/me")
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"

      invalid =
        build_conn()
        |> put_req_header("authorization", "Bearer malformed")
        |> get("/api/v1/me")

      assert invalid.status == 401
      assert json_response(invalid, 401)["error"]["code"] == "unauthorized"
    end

    test "rejects expired mobile tokens" do
      user = user_fixture()
      {token, token_struct} = Accounts.generate_mobile_token(user)
      old = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)

      Repo.update_all(
        from(t in UserToken, where: t.id == ^token_struct.id),
        set: [inserted_at: DateTime.truncate(old, :second)]
      )

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end

    test "rejects revoked mobile tokens" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)
      :ok = Accounts.delete_mobile_token(token)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 401
    end

    test "bearer auth does not need a browser session cookie" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/me")

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []
      assert conn.private[:plug_session] == nil
    end
  end

  describe "DELETE /api/v1/me" do
    test "requires a valid bearer token" do
      conn = delete(build_conn(), "/api/v1/me", %{"confirm" => "DELETE"})
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"

      invalid =
        build_conn()
        |> put_req_header("authorization", "Bearer malformed")
        |> delete("/api/v1/me", %{"confirm" => "DELETE"})

      assert invalid.status == 401
    end

    test "rejects a missing or wrong confirm without deleting the account" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)

      for body <- [%{}, %{"confirm" => nil}, %{"confirm" => "delete"}, %{"confirm" => "yes"}] do
        conn =
          build_conn()
          |> put_bearer(token)
          |> delete("/api/v1/me", body)

        assert conn.status == 422
        payload = json_response(conn, 422)
        assert payload["error"]["code"] == "validation_error"

        assert payload["error"]["fields"] == %{
                 "confirm" => ["type DELETE to confirm account deletion"]
               }

        assert Accounts.get_user(user.id)
      end

      assert get(put_bearer(build_conn(), token), "/api/v1/me").status == 200
    end

    test "deletes the account and all user-owned data, invalidates tokens, and preserves others" do
      user = user_fixture()
      other = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)
      {session_token, _} = Accounts.generate_user_session_token(user)
      {other_token, _} = Accounts.generate_mobile_token(other)

      {:ok, _} = Settings.update_user_settings(user.id, %{theme: "dark"})
      {:ok, _} = Settings.update_user_settings(other.id, %{theme: "warm"})

      entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ", hsk_level: 1})
      other_entry = dictionary_entry_fixture(%{simplified: "好", pinyin: "hǎo", hsk_level: 1})

      {:ok, tag} = Vocabulary.create_tag(user.id, "Mine")
      {:ok, other_tag} = Vocabulary.create_tag(other.id, "Other")
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      {:ok, _} = Vocabulary.add_word_tag(user.id, entry.id, tag.id)
      {:ok, _} = Vocabulary.mark_word(other.id, other_entry.id, "known")
      {:ok, _} = Vocabulary.add_word_tag(other.id, other_entry.id, other_tag.id)

      authored =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: user.id,
          hsk_level: 1,
          cover_image_url: "custom/covers/authored.svg"
        })

      authored_chapter = chapter_fixture(authored, %{position: 0})
      authored_sentence = sentence_fixture(authored_chapter, %{position: 0})

      token_fixture(authored_sentence, %{
        position: 0,
        dictionary_entry_id: entry.id,
        hsk_level: 1
      })

      {:ok, user} = Accounts.accept_terms(user)

      {:ok, _request} =
        CustomStories.create_request(
          user.id,
          %{"word_list" => "你", "hsk_level" => 1},
          enqueue_fun: fn _ -> :ok end
        )

      other_story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: other.id,
          hsk_level: 1,
          cover_image_url: "custom/covers/other.svg"
        })

      other_chapter = chapter_fixture(other_story, %{position: 0})
      other_sentence = sentence_fixture(other_chapter, %{position: 0})

      {:ok, _} = CustomStories.toggle_upvote(other_story.id, user.id)
      {:ok, _} = CustomStories.toggle_upvote(other_story.id, other.id)

      {:ok, _user_report} =
        Moderation.report_story(user.id, other_story.id, %{"reason" => "spam"})

      {:ok, _other_report} =
        Moderation.report_story(other.id, other_story.id, %{"reason" => "other"})

      {:ok, _} = Moderation.block_author(user.id, other.username)
      {:ok, _} = Moderation.block_author(other.id, user.username)

      {:ok, _} =
        Library.update_user_story_progress(user.id, other_story.id, %{
          chapter_id: other_chapter.id,
          sentence_id: other_sentence.id,
          percent_complete: 25.0
        })

      {:ok, _} = ListeningMisses.record_result(user.id, other_sentence.id, 40)
      {:ok, _} = ListeningHistory.record_seen(user.id, other_sentence.id)
      _ = SyncRevision.current(user.id)
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      :ok = SyncRevision.put_listening_cleared_at(user.id, "zh", now)
      :ok = Vocabulary.put_tag_tombstone(user.id, "OldTag", nil, DateTime.utc_now())

      %UserListeningMissTombstone{user_id: user.id, sentence_id: other_sentence.id}
      |> UserListeningMissTombstone.changeset(%{cleared_at: now})
      |> Repo.insert!()

      {:ok, attempt} = Practice.start_attempt(user.id, :word, entry)

      %SyllableResult{attempt_id: attempt.id}
      |> SyllableResult.changeset(%{index: 0, hanzi: "你", policy_outcome: "exact"})
      |> Repo.insert!()

      conn =
        build_conn()
        |> put_bearer(token)
        |> delete("/api/v1/me", %{"confirm" => "DELETE"})

      assert conn.status == 204
      assert conn.resp_body == ""
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

      assert Accounts.get_user(user.id) == nil

      assert Repo.aggregate(from(t in UserToken, where: t.user_id == ^user.id), :count, :id) == 0

      assert Repo.aggregate(
               from(s in UserSettings, where: s.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(p in UserWordProgress, where: p.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(from(t in Tag, where: t.user_id == ^user.id), :count, :id) == 0

      assert Repo.aggregate(
               from(w in WordTag,
                 join: p in UserWordProgress,
                 on: p.id == w.user_word_progress_id,
                 where: p.user_id == ^user.id
               ),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(p in UserStoryProgress, where: p.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(m in UserListeningMiss, where: m.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(h in UserListeningHistory, where: h.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(r in SyncRevision, where: r.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(w in ListeningClearWatermark, where: w.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(t in UserListeningMissTombstone, where: t.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(from(t in TagTombstone, where: t.user_id == ^user.id), :count, :id) ==
               0

      assert Repo.aggregate(
               from(r in LanguageApp.CustomStories.Request, where: r.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(a in Attempt, where: a.user_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(s in SyllableResult,
                 join: a in Attempt,
                 on: a.id == s.attempt_id,
                 where: a.user_id == ^user.id
               ),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(r in UserStoryReport, where: r.reporter_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.aggregate(
               from(b in UserBlockedAuthor, where: b.blocker_id == ^user.id),
               :count,
               :id
             ) == 0

      assert Repo.get(Story, authored.id) == nil
      assert Repo.get(Chapter, authored_chapter.id) == nil
      assert Repo.get(Sentence, authored_sentence.id) == nil

      assert Repo.aggregate(
               from(t in Token, where: t.sentence_id == ^authored_sentence.id),
               :count,
               :id
             ) ==
               0

      # Another user's account and data are preserved.
      assert Accounts.get_user(other.id)
      assert Repo.get(Story, other_story.id)
      assert Repo.get_by(UserSettings, user_id: other.id)
      assert Repo.get_by(UserWordProgress, user_id: other.id, dictionary_entry_id: other_entry.id)
      assert Repo.get_by(Tag, user_id: other.id, name: "Other")
      assert Moderation.blocked?(other.id, user.username)
      assert CustomStories.upvoted?(other_story.id, other.id)
      assert length(Moderation.list_story_reports(other_story.id)) == 1
      assert CustomStories.upvotes_count(other_story.id) == 1

      # Existing tokens are invalidated and login with the old credentials fails.
      assert get(put_bearer(build_conn(), token), "/api/v1/me").status == 401
      assert get(put_bearer(build_conn(), other_token), "/api/v1/me").status == 200

      assert Accounts.get_user_by_session_token(session_token) == nil
      assert Accounts.authenticate_user(user.username, "password1234") == :error

      login =
        post(build_conn(), "/api/v1/auth/login", %{
          "username" => user.username,
          "password" => "password1234"
        })

      assert login.status == 401

      community = get(build_conn(), "/api/v1/community/stories") |> json_response(200)

      refute Enum.any?(community["stories"], fn entry ->
               entry["author_username"] == user.username
             end)

      assert Repo.get(Story, other_story.id)
    end
  end
end
