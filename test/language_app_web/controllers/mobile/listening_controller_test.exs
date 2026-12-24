defmodule LanguageAppWeb.Mobile.ListeningControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Content.DeepSeek.Fake
  alias LanguageApp.Library.ListeningMisses
  alias LanguageApp.Library.UserListeningMiss
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.RateLimiter
  alias LanguageApp.Repo

  setup do
    start_supervised!(Fake)
    Fake.reset()
    original = Application.get_env(:language_app, LanguageApp.Content.DeepSeek)
    Application.put_env(:language_app, LanguageApp.Content.DeepSeek, adapter: Fake)
    on_exit(fn -> restore_env(original) end)

    user = user_fixture()
    {token, _} = Accounts.generate_mobile_token(user)
    other = user_fixture()
    {other_token, _} = Accounts.generate_mobile_token(other)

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
      sentence_fixture(chapter1, %{
        position: 0,
        hsk_level: 1,
        zh_text: "你好！",
        pinyin: "Nǐ hǎo!",
        en_text: "Hello!"
      })

    %{
      user: user,
      token: token,
      other: other,
      other_token: other_token,
      story1: story1,
      chapter1: chapter1,
      sentence1: sentence1
    }
  end

  describe "POST /api/v1/listening/grade" do
    test "grades a wrong answer, persists a miss and listening history", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      Fake.set(grade: [%{"score" => 40}])

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{
          "sentence_id" => 101_001,
          "answer" => "definitely wrong"
        })

      assert conn.status == 200
      assert json_response(conn, 200) == %{"score" => 40, "passed" => false}

      miss = Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
      assert miss.miss_count == 1
      assert miss.last_score == 40
      assert miss.last_missed_at != nil

      history =
        Repo.get_by(LanguageApp.Library.UserListeningHistory,
          user_id: user.id,
          sentence_id: sentence1.id
        )

      assert history.attempt_count == 1

      assert [call] = Fake.calls()
      assert call.type == :grade
      assert call.input |> elem(1) == "definitely wrong"
    end

    test "failing twice increments miss_count and a passing answer clears the miss", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      Fake.set(grade: [%{"score" => 40}, %{"score" => 60}, %{"score" => 100}])

      for _ <- 1..2 do
        body =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "wrong"})
          |> json_response(200)

        refute body["passed"]
      end

      miss = Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
      assert miss.miss_count == 2
      assert miss.last_score == 60

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "你好！"})
        |> json_response(200)

      assert body == %{"score" => 100, "passed" => true}
      assert Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id) == nil

      history =
        Repo.get_by(LanguageApp.Library.UserListeningHistory,
          user_id: user.id,
          sentence_id: sentence1.id
        )

      assert history.attempt_count == 3
    end

    test "rejects unknown, draft, and custom sentences", %{token: token} do
      draft_story =
        story_fixture(%{
          status: "draft",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-03.svg",
          title_zh: "你是哪国人？",
          hsk_level: 1
        })

      draft_chapter = chapter_fixture(draft_story, %{position: 0})

      _draft_sentence =
        sentence_fixture(draft_chapter, %{
          position: 0,
          zh_text: "你是哪国人？",
          en_text: "Where are you from?"
        })

      custom_story =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/listening.svg"
        })

      custom_chapter = chapter_fixture(custom_story, %{position: 0})

      custom_sentence =
        sentence_fixture(custom_chapter, %{position: 0, zh_text: "定制", en_text: "Custom"})

      missing_id = 999_999_999
      draft_mobile_id = 301_001
      custom_mobile_id = ContentIds.custom_sentence_id(custom_sentence.id)

      for sentence_id <- [missing_id, draft_mobile_id, custom_mobile_id] do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/listening/grade", %{"sentence_id" => sentence_id, "answer" => "你好"})

        assert conn.status == 404, "expected 404 for #{sentence_id}"
        assert json_response(conn, 404)["error"]["code"] == "not_found"
      end

      missing_field =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{"answer" => "你好"})

      assert missing_field.status == 422
      assert json_response(missing_field, 422)["error"]["fields"]["sentence_id"]

      assert Fake.calls() == []
    end

    test "rejects blank, non-string, and too-long answers with 422 fields.answer", %{
      token: token
    } do
      too_long = String.duplicate("字", 301)

      for {answer, message} <- [
            {"", "can't be blank"},
            {"   \n\t ", "can't be blank"},
            {123, "is invalid"},
            {nil, "is invalid"},
            {too_long, "must be 300 characters or fewer"}
          ] do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => answer})

        assert conn.status == 422
        body = json_response(conn, 422)
        assert body["error"]["code"] == "validation_error"
        assert body["error"]["fields"]["answer"] == [message]
      end

      assert Fake.calls() == []
    end

    test "rate limits grading with the shared web key (30 / 5 min) and Retry-After", %{
      user: user,
      token: token
    } do
      Fake.set(grade: %{"score" => 40})

      for _ <- 1..30 do
        assert :ok = RateLimiter.hit({:listening_grade, user.id}, 30, 300_000)
      end

      limited =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "你好"})

      assert limited.status == 429
      assert [retry_after] = get_resp_header(limited, "retry-after")
      assert retry_after =~ ~r/^\d+$/
      assert json_response(limited, 429)["error"]["code"] == "rate_limited"
      assert Fake.calls() == []

      RateLimiter.reset()

      ok =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "你好"})

      assert ok.status == 200
    end

    test "maps provider errors to generic 503 grader_unavailable without leaking details", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      Fake.set(
        grade: [
          %{"score" => 40},
          {:error, {:http_error, 500, "secret-key"}},
          {:error, :timeout}
        ]
      )

      first =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "wrong"})

      assert first.status == 200
      assert json_response(first, 200) == %{"score" => 40, "passed" => false}

      for _ <- 1..2 do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "wrong"})

        assert conn.status == 503
        body = json_response(conn, 503)
        assert body["error"]["code"] == "grader_unavailable"

        assert body["error"]["message"] ==
                 "We couldn't check your answer right now. Please try again."

        refute conn.resp_body =~ "timeout"
        refute conn.resp_body =~ "secret-key"
        refute conn.resp_body =~ "DeepSeek"
        refute conn.resp_body =~ "deepseek"
      end

      # Only the first successful grade persisted a miss; provider failure did not.
      miss = Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
      assert miss.miss_count == 1

      history =
        Repo.get_by(LanguageApp.Library.UserListeningHistory,
          user_id: user.id,
          sentence_id: sentence1.id
        )

      assert history.attempt_count == 1
      assert listening_history_count(user) == 1
    end

    test "returns a safe 503 envelope when miss persistence fails", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      Fake.set(
        grade: fn _sentence, _answer ->
          Repo.delete_all(from s in LanguageApp.Library.Sentence, where: s.id == ^sentence1.id)
          %{"score" => 40}
        end
      )

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "wrong"})

      assert conn.status == 503
      body = json_response(conn, 503)
      assert body["error"]["code"] == "listening_unavailable"
      assert is_binary(body["error"]["message"])
      refute conn.resp_body =~ "FOREIGN KEY"
      refute conn.resp_body =~ "constraint"

      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence1.id)
    end

    test "isolates misses per user and requires authentication", %{
      token: token,
      other_token: other_token
    } do
      Fake.set(grade: %{"score" => 40})

      build_conn()
      |> put_req_header("authorization", "Bearer #{other_token}")
      |> post("/api/v1/listening/grade", %{"sentence_id" => 101_001, "answer" => "wrong"})
      |> assert_status(200)

      miss_count = Repo.aggregate(from(m in UserListeningMiss), :count, :id)
      assert miss_count == 1

      unauth =
        post(build_conn(), "/api/v1/listening/grade", %{
          "sentence_id" => 101_001,
          "answer" => "你好"
        })

      assert unauth.status == 401

      unauth_misses = get(build_conn(), "/api/v1/listening/misses")
      assert unauth_misses.status == 401
      _ = token
    end
  end

  describe "GET /api/v1/listening/misses" do
    test "returns all nine string-keyed counts and focus mobile sentence IDs", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/listening/misses")
        |> json_response(200)

      assert Map.keys(body) |> Enum.sort() == ["focus_sentence_ids", "missed_counts"]
      assert body["missed_counts"] == Map.new(1..9, fn level -> {Integer.to_string(level), 0} end)
      assert body["focus_sentence_ids"] == []

      story2 =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-02.svg",
          title_zh: "你饿吗？",
          hsk_level: 1
        })

      chapter2 = chapter_fixture(story2, %{position: 0})

      sentence2 =
        sentence_fixture(chapter2, %{
          position: 0,
          hsk_level: 1,
          zh_text: "你饿吗？",
          pinyin: "Nǐ è ma?",
          en_text: "Are you hungry?"
        })

      {:ok, _} = ListeningMisses.record_result(user.id, sentence1.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, sentence2.id, 30)

      # A miss for a level-3 sentence in another story.
      story3 =
        story_fixture(%{
          status: "published",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-03.svg",
          title_zh: "你是哪国人？",
          hsk_level: 3
        })

      chapter3 = chapter_fixture(story3, %{position: 0})

      sentence3 =
        sentence_fixture(chapter3, %{
          position: 0,
          hsk_level: 3,
          zh_text: "你是哪国人？",
          pinyin: "Nǐ shì nǎ guó rén?",
          en_text: "Where are you from?"
        })

      {:ok, _} = ListeningMisses.record_result(user.id, sentence3.id, 20)

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/listening/misses")
        |> json_response(200)

      counts = body["missed_counts"]
      assert counts["1"] == 2
      assert counts["3"] == 1
      assert counts["2"] == 0
      assert counts["9"] == 0
      assert length(Map.keys(counts)) == 9

      assert body["focus_sentence_ids"] == [101_001, 201_001, 301_001]
    end

    test "filters mobile-compatible seed misses before applying the per-level limit", %{
      user: user,
      token: token,
      sentence1: sentence1
    } do
      generated_story =
        story_fixture(%{
          status: "published",
          source: "generated",
          hsk_level: 1,
          cover_image_url: "generated/covers/listening-focus.svg"
        })

      generated_chapter = chapter_fixture(generated_story, %{position: 0})

      generated_sentences =
        for position <- 0..9 do
          sentence_fixture(generated_chapter, %{
            position: position,
            hsk_level: 1,
            zh_text: "生成句子#{position}",
            pinyin: "shēng chéng jù zi",
            en_text: "Generated sentence #{position}"
          })
        end

      generated_sentences
      |> Enum.with_index()
      |> Enum.each(fn {sentence, index} ->
        {:ok, _} =
          ListeningMisses.record_result(user.id, sentence.id, 30,
            now: DateTime.add(~U[2026-12-21 10:00:00Z], index, :second)
          )
      end)

      {:ok, _} =
        ListeningMisses.record_result(user.id, sentence1.id, 20, now: ~U[2026-12-22 10:00:00Z])

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/listening/misses")
        |> json_response(200)

      assert body["focus_sentence_ids"] == [101_001]
    end

    test "returns only seed mobile sentence IDs and ignores non-seed/non-official focus rows", %{
      user: user,
      token: token
    } do
      generated =
        story_fixture(%{
          status: "published",
          source: "generated",
          hsk_level: 1
        })

      chapter = chapter_fixture(generated, %{position: 0})

      sentence =
        sentence_fixture(chapter, %{
          position: 0,
          hsk_level: 1,
          zh_text: "生成句子",
          pinyin: "shēng chéng jù zi",
          en_text: "Generated sentence"
        })

      {:ok, _} = ListeningMisses.record_result(user.id, sentence.id, 10)

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/listening/misses")
        |> json_response(200)

      assert body["focus_sentence_ids"] == []
    end

    test "isolates per user", %{
      user: user,
      other_token: other_token,
      token: token,
      sentence1: sentence1
    } do
      {:ok, _} = ListeningMisses.record_result(user.id, sentence1.id, 10)

      other_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/listening/misses")
        |> json_response(200)

      assert other_body["focus_sentence_ids"] == [101_001]

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{other_token}")
        |> get("/api/v1/listening/misses")
        |> json_response(200)

      assert body["focus_sentence_ids"] == []
      assert body["missed_counts"]["1"] == 0
    end
  end

  defp assert_status(conn, status) do
    assert conn.status == status
    conn
  end

  defp listening_history_count(_user) do
    Repo.aggregate(LanguageApp.Library.UserListeningHistory, :count, :id)
  end

  defp restore_env(nil), do: Application.delete_env(:language_app, LanguageApp.Content.DeepSeek)

  defp restore_env(value),
    do: Application.put_env(:language_app, LanguageApp.Content.DeepSeek, value)
end
