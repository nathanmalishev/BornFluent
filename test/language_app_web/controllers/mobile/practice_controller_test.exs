defmodule LanguageAppWeb.Mobile.PracticeControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageApp.Practice
  alias LanguageApp.Practice.{Concurrency}
  alias LanguageApp.Practice.Assessment.Fake
  alias LanguageApp.Practice.Attempt
  alias LanguageApp.Repo

  setup do
    tmp_dir =
      Path.join(System.tmp_dir!(), "mobile-practice-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf(tmp_dir) end)

    start_supervised!(Fake)
    Fake.reset()

    user = user_fixture()
    {token, _} = Accounts.generate_mobile_token(user)
    other = user_fixture()
    {other_token, _} = Accounts.generate_mobile_token(other)

    entry = dictionary_entry_fixture(%{simplified: "你", pinyin: "nǐ", hsk_level: 1})

    story =
      story_fixture(%{
        status: "published",
        source: "seed",
        cover_image_url: "seed/covers/authored-hsk1-01.svg",
        title_zh: "你好！",
        hsk_level: 1
      })

    chapter = chapter_fixture(story, %{position: 0})

    sentence =
      sentence_fixture(chapter, %{
        position: 0,
        hsk_level: 1,
        zh_text: "你好，世界！",
        pinyin: "nǐ hǎo, shì jiè!",
        en_text: "Hello, world!",
        audio_url: "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3"
      })

    token_fixture(sentence, %{
      position: 0,
      surface: "你好",
      pinyin: "nǐ hǎo",
      char_start: 0,
      char_end: 2
    })

    token_fixture(sentence, %{
      position: 1,
      surface: "世界",
      pinyin: "shì jiè",
      char_start: 3,
      char_end: 5
    })

    %{
      user: user,
      token: token,
      other: other,
      other_token: other_token,
      entry: entry,
      story: story,
      chapter: chapter,
      sentence: sentence,
      tmp_dir: tmp_dir
    }
  end

  describe "GET /api/v1/practice/config" do
    test "returns enabled boolean publicly" do
      conn = get(build_conn(), "/api/v1/practice/config")
      assert conn.status == 200
      assert json_response(conn, 200) == %{"enabled" => true}

      original = Application.get_env(:language_app, :practice_enabled, true)
      on_exit(fn -> Application.put_env(:language_app, :practice_enabled, original) end)
      Application.put_env(:language_app, :practice_enabled, false)

      disabled = get(build_conn(), "/api/v1/practice/config")
      assert json_response(disabled, 200) == %{"enabled" => false}
    end
  end

  describe "POST /api/v1/practice/assess" do
    test "returns 200 with translated word result, chart, and no persisted audio", %{
      user: user,
      token: token,
      tmp_dir: tmp_dir
    } do
      upload = upload(tmp_dir, "fake-audio-bytes", "nihao.webm", "audio/webm;codecs=opus")

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload
        })

      assert conn.status == 200
      refute File.exists?(upload.path)

      body = json_response(conn, 200)
      assert Map.keys(body) |> Enum.sort() == ["attempt_id", "result"]
      assert is_integer(body["attempt_id"])

      result = body["result"]
      assert result["attempt_id"] == body["attempt_id"]
      assert result["kind"] == "word"
      assert result["text"] == "你"
      assert result["sentence_id"] == nil
      assert result["dictionary_entry_id"] == 271
      assert is_map(result["chart"])
      assert is_map(result["scores"])
      assert is_list(result["syllables"])
      refute conn.resp_body =~ "fake-audio-bytes"
      refute Map.has_key?(result, "audio")

      attempt = Practice.get_attempt(user.id, body["attempt_id"])
      assert attempt.user_id == user.id
      assert attempt.kind == "word"

      assert attempt.dictionary_entry_id ==
               Repo.get_by(LanguageApp.Vocabulary.DictionaryEntry, simplified: "你", pinyin: "nǐ").id

      assert [call] = Fake.calls()
      assert call.opts[:filename] == "nihao.webm"
      assert call.opts[:content_type] == "audio/webm"
      assert call.opts[:task] == "isolated_word"
    end

    test "returns 200 with translated sentence ID and characters", %{
      user: user,
      token: token,
      tmp_dir: tmp_dir
    } do
      upload = upload(tmp_dir)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "sentence",
          "target_id" => "101001",
          "audio" => upload
        })

      assert conn.status == 200
      body = json_response(conn, 200)
      assert is_integer(body["attempt_id"])

      result = body["result"]
      assert result["kind"] == "sentence"
      assert result["sentence_id"] == 101_001
      assert result["text"] == "你好，世界！"
      assert is_list(result["characters"])
      assert length(result["characters"]) == 4
      assert is_map(result["chart"])

      attempt = Practice.get_attempt(user.id, body["attempt_id"])
      assert attempt.user_id == user.id
      assert attempt.kind == "sentence"

      assert [call] = Fake.calls()
      assert call.opts[:task] == "connected_speech"
      refute Keyword.has_key?(call.opts, :pinyin)
    end

    test "validates kind, target_id, and audio in order with 422 fields", %{
      user: user,
      token: token,
      tmp_dir: tmp_dir
    } do
      upload = fn -> upload(tmp_dir) end

      cases = [
        {%{"kind" => "paragraph", "target_id" => "271", "audio" => upload.()}, "kind",
         "must be word or sentence"},
        {%{"target_id" => "271", "audio" => upload.()}, "kind", "must be word or sentence"},
        {%{"kind" => "word", "target_id" => "abc", "audio" => upload.()}, "target_id",
         "must be a valid target id"},
        {%{"kind" => "word", "target_id" => "0", "audio" => upload.()}, "target_id",
         "must be a valid target id"},
        {%{"kind" => "word", "target_id" => "999999", "audio" => upload.()}, "target_id",
         "does not exist"},
        {%{"kind" => "sentence", "target_id" => "999999999", "audio" => upload.()}, "target_id",
         "does not exist"},
        {%{"kind" => "word", "target_id" => "271"}, "audio", "is required"},
        {%{
           "kind" => "word",
           "target_id" => "271",
           "audio" => upload(tmp_dir, "abc", "test.pdf", "application/pdf")
         }, "audio", "is not a supported audio format"},
        {%{
           "kind" => "word",
           "target_id" => "271",
           "audio" => upload(tmp_dir, "", "empty.webm", "audio/webm")
         }, "audio", "must not be empty"},
        {%{
           "kind" => "word",
           "target_id" => "271",
           "audio" => upload(tmp_dir, String.duplicate("a", 8 * 1024 * 1024 + 1))
         }, "audio", "must be 8 MB or smaller"}
      ]

      for {params, field, message} <- cases do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/practice/assess", params)

        assert conn.status == 422, "expected 422 for #{field}: #{message}"
        body = json_response(conn, 422)
        assert body["error"]["code"] == "validation_error"
        assert body["error"]["fields"][field] == [message]
      end

      assert Repo.aggregate(Attempt, :count, :id) == 0
      assert Fake.calls() == []
      _ = user
    end

    test "rejects draft/custom sentence targets with 422 target_id does not exist", %{
      token: token,
      tmp_dir: tmp_dir
    } do
      draft =
        story_fixture(%{
          status: "draft",
          source: "seed",
          cover_image_url: "seed/covers/authored-hsk1-03.svg",
          title_zh: "你是哪国人？",
          hsk_level: 1
        })

      draft_chapter = chapter_fixture(draft, %{position: 0})

      _draft_sentence =
        sentence_fixture(draft_chapter, %{position: 0, zh_text: "你是哪国人？", en_text: "Where?"})

      custom =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/practice.svg"
        })

      custom_chapter = chapter_fixture(custom, %{position: 0})

      custom_sentence =
        sentence_fixture(custom_chapter, %{position: 0, zh_text: "定制", en_text: "Custom"})

      for target <- [
            "301001",
            "#{LanguageApp.MobileAPI.ContentIds.custom_sentence_id(custom_sentence.id)}"
          ] do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/practice/assess", %{
            "kind" => "sentence",
            "target_id" => target,
            "audio" => upload(tmp_dir)
          })

        assert conn.status == 422
        assert json_response(conn, 422)["error"]["fields"]["target_id"] == ["does not exist"]
      end

      assert Repo.aggregate(Attempt, :count, :id) == 0
    end

    test "returns 503 assessment_unavailable after basic field validation when disabled", %{
      token: token,
      tmp_dir: tmp_dir
    } do
      original = Application.get_env(:language_app, :practice_enabled, true)
      on_exit(fn -> Application.put_env(:language_app, :practice_enabled, original) end)
      Application.put_env(:language_app, :practice_enabled, false)

      ok_fields =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert ok_fields.status == 503
      body = json_response(ok_fields, 503)
      assert body["error"]["code"] == "assessment_unavailable"
      assert body["error"]["message"] == "Speaking assessment is not configured."

      bad_kind =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "bad",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert bad_kind.status == 422
      assert json_response(bad_kind, 422)["error"]["fields"]["kind"]

      bad_target =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "999999",
          "audio" => upload(tmp_dir)
        })

      assert bad_target.status == 422
      assert json_response(bad_target, 422)["error"]["fields"]["target_id"]

      missing_audio =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{"kind" => "word", "target_id" => "271"})

      assert missing_audio.status == 422
      assert json_response(missing_audio, 422)["error"]["fields"]["audio"]

      assert Repo.aggregate(Attempt, :count, :id) == 0
      assert Fake.calls() == []
    end

    test "maps provider errors safely without leaking details", %{
      token: token,
      tmp_dir: tmp_dir
    } do
      Fake.set(assess: [Fake.error_fixture(:invalid_audio)])

      invalid_audio =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert invalid_audio.status == 422
      assert json_response(invalid_audio, 422)["error"]["code"] == "invalid_audio"

      Fake.set(assess: [Fake.error_fixture(:insufficient_credits)])

      upstream =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert upstream.status == 503
      body = json_response(upstream, 503)
      assert body["error"]["code"] == "practice_unavailable"

      refute upstream.resp_body =~ "toneperfect"
      refute upstream.resp_body =~ "insufficient_credits"
      refute upstream.resp_body =~ "tp_test"
      refute upstream.resp_body =~ "Insufficient credits"

      Fake.set(assess: [Fake.error_fixture(:rate_limit)])

      rate_limited =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert rate_limited.status == 429
      assert json_response(rate_limited, 429)["error"]["code"] == "rate_limited"

      Fake.set(assess: [Fake.error_fixture(:not_configured)])

      not_configured =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert not_configured.status == 503
      assert json_response(not_configured, 503)["error"]["code"] == "assessment_unavailable"
    end

    test "returns 200 unassessable result for different_content provider error", %{
      token: token,
      tmp_dir: tmp_dir
    } do
      Fake.set(
        assess:
          {:error,
           {:toneperfect, :different_content,
            %{status: 422, code: "different_content", message: "different text"}}}
      )

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert conn.status == 200
      body = json_response(conn, 200)
      assert body["result"]["kind"] == "word"
      assert body["result"]["assessable"] == false
      assert body["result"]["reason"] == "different_content"
    end

    test "maps concurrency busy to 503 practice_busy", %{token: token, tmp_dir: tmp_dir} do
      Concurrency.reset()
      on_exit(fn -> Concurrency.reset() end)
      assert :ok = Concurrency.acquire()
      assert :ok = Concurrency.acquire()

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert conn.status == 503
      assert json_response(conn, 503)["error"]["code"] == "practice_busy"

      Concurrency.reset()

      ok =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert ok.status == 200
    end

    test "rate limits per user with Retry-After header", %{token: token, tmp_dir: tmp_dir} do
      original = Application.get_env(:language_app, Practice)
      on_exit(fn -> Application.put_env(:language_app, Practice, original) end)

      Application.put_env(
        :language_app,
        Practice,
        Keyword.merge(original, rate_limit: 1, rate_window_ms: 60_000)
      )

      first =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert first.status == 200

      second =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })

      assert second.status == 429
      assert [retry_after] = get_resp_header(second, "retry-after")
      assert retry_after =~ ~r/^\d+$/
      assert json_response(second, 429)["error"]["code"] == "rate_limited"
      assert length(Fake.calls()) == 1
    end

    test "requires authentication" do
      conn =
        post(build_conn(), "/api/v1/practice/assess", %{"kind" => "word", "target_id" => "271"})

      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
      assert Repo.aggregate(Attempt, :count, :id) == 0
    end
  end

  describe "GET /api/v1/practice/attempts/:id" do
    test "returns translated word and sentence results for the owner", %{
      token: token,
      tmp_dir: tmp_dir
    } do
      word_attempt_id =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })
        |> json_response(200)
        |> Map.fetch!("attempt_id")

      sentence_attempt_id =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "sentence",
          "target_id" => "101001",
          "audio" => upload(tmp_dir)
        })
        |> json_response(200)
        |> Map.fetch!("attempt_id")

      word_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/practice/attempts/#{word_attempt_id}")
        |> json_response(200)

      assert word_body["attempt_id"] == word_attempt_id
      assert word_body["result"]["kind"] == "word"
      assert word_body["result"]["dictionary_entry_id"] == 271
      assert is_map(word_body["result"]["chart"])

      sentence_body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/practice/attempts/#{sentence_attempt_id}")
        |> json_response(200)

      assert sentence_body["attempt_id"] == sentence_attempt_id
      assert sentence_body["result"]["kind"] == "sentence"
      assert sentence_body["result"]["sentence_id"] == 101_001
      assert is_list(sentence_body["result"]["characters"])
    end

    test "returns 404 attempt_not_found for other users and malformed/missing ids", %{
      token: token,
      other_token: other_token,
      tmp_dir: tmp_dir
    } do
      attempt_id =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/practice/assess", %{
          "kind" => "word",
          "target_id" => "271",
          "audio" => upload(tmp_dir)
        })
        |> json_response(200)
        |> Map.fetch!("attempt_id")

      for {tok, id} <- [
            {other_token, "#{attempt_id}"},
            {token, "999999"},
            {token, "abc"}
          ] do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{tok}")
          |> get("/api/v1/practice/attempts/#{id}")

        assert conn.status == 404
        assert json_response(conn, 404)["error"]["code"] == "attempt_not_found"
      end
    end

    test "requires authentication" do
      conn = get(build_conn(), "/api/v1/practice/attempts/1")
      assert conn.status == 401
    end
  end

  defp upload(
         tmp_dir,
         content \\ "fake-audio-bytes",
         filename \\ "nihao.webm",
         content_type \\ "audio/webm"
       ) do
    path = Path.join(tmp_dir, "upload-#{System.unique_integer([:positive])}")

    path =
      if is_binary(filename) do
        path <> Path.extname(filename)
      else
        path
      end

    File.write!(path, content)
    %Plug.Upload{path: path, filename: filename, content_type: content_type}
  end
end
