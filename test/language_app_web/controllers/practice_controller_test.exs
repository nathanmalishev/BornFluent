defmodule LanguageAppWeb.PracticeControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias LanguageApp.Practice
  alias LanguageApp.Practice.{Assessment, Concurrency}
  alias LanguageApp.Practice.Assessment.Fake
  alias LanguageApp.Repo
  alias LanguageApp.Storage.Local

  setup %{conn: conn} do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "practice-controller-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf(tmp_dir) end)

    start_supervised!(Fake)
    Fake.reset()

    %{conn: conn, tmp_dir: tmp_dir}
  end

  defp upload(
         tmp_dir,
         content \\ "fake-audio-bytes",
         filename \\ "nihao.webm",
         content_type \\ "audio/webm"
       ) do
    path = Path.join(tmp_dir, "upload-#{System.unique_integer([:positive])}")

    if is_binary(filename) do
      extension = Path.extname(filename)
      path = path <> extension
      File.write!(path, content)

      %Plug.Upload{
        path: path,
        filename: filename,
        content_type: content_type
      }
    else
      File.write!(path, content)
      %Plug.Upload{path: path, filename: filename, content_type: content_type}
    end
  end

  defp assess_params(entry, upload, overrides \\ %{}) do
    Map.merge(
      %{
        "audio" => upload,
        "kind" => "word",
        "target_id" => Integer.to_string(entry.id)
      },
      overrides
    )
  end

  defp sentence_fixture_for_practice(attrs \\ %{}) do
    story = story_fixture(%{status: "published", hsk_level: 1})
    chapter = chapter_fixture(story)

    sentence =
      sentence_fixture(
        chapter,
        Map.merge(
          %{
            zh_text: "你好，世界！",
            pinyin: "nǐ hǎo, shì jiè!",
            en_text: "Hello, world!",
            audio_url: "audio/lesson/sentence.mp3"
          },
          Map.new(attrs)
        )
      )

    token_fixture(sentence, %{
      position: 0,
      surface: "你好",
      pinyin: "nǐ hǎo",
      char_start: 0,
      char_end: 2,
      start_ms: 0,
      end_ms: 400
    })

    token_fixture(sentence, %{
      position: 1,
      surface: "世界",
      pinyin: "shì jiè",
      char_start: 3,
      char_end: 5,
      start_ms: 400,
      end_ms: 800
    })

    LanguageApp.Practice.get_practice_sentence(sentence.id)
  end

  defp word_entry(attrs \\ %{}) do
    dictionary_entry_fixture(
      Map.merge(
        %{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        },
        Map.new(attrs)
      )
    )
  end

  describe "browser security headers" do
    test "allows same-origin microphone access in permissions-policy", %{conn: conn} do
      conn = get(conn, ~p"/")

      assert get_resp_header(conn, "permissions-policy") == [
               "camera=(), microphone=(self), geolocation=()"
             ]
    end
  end

  describe "authentication" do
    test "requires login before assessing", %{conn: conn, tmp_dir: tmp_dir} do
      entry = word_entry()
      upload = upload(tmp_dir)

      conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))

      assert redirected_to(conn) == "/users/log-in"
      assert Repo.aggregate(LanguageApp.Practice.Attempt, :count) == 0
    end
  end

  describe "validation" do
    setup :register_and_log_in_user

    test "rejects missing audio", %{conn: conn} do
      entry = word_entry()

      conn =
        post(conn, ~p"/practice/assess", %{"kind" => "word", "target_id" => entry.id})

      assert json_response(conn, 422)["error"]["code"] == "missing_audio"
      assert Repo.aggregate(LanguageApp.Practice.Attempt, :count) == 0
    end

    test "rejects unsupported content type", %{conn: conn, tmp_dir: tmp_dir} do
      entry = word_entry()
      upload = upload(tmp_dir, "pdf", "nihao.pdf", "application/pdf")

      conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))

      assert json_response(conn, 422)["error"]["code"] == "unsupported_audio_type"
      assert Repo.aggregate(LanguageApp.Practice.Attempt, :count) == 0
    end

    test "rejects oversized audio", %{conn: conn, tmp_dir: tmp_dir} do
      entry = word_entry()
      oversized = :binary.copy("a", 8 * 1024 * 1024 + 1)
      upload = upload(tmp_dir, oversized)

      conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))

      assert json_response(conn, 422)["error"]["code"] == "audio_too_large"
      assert Repo.aggregate(LanguageApp.Practice.Attempt, :count) == 0
    end

    test "rejects missing, unknown and non-integer targets", %{conn: conn, tmp_dir: tmp_dir} do
      upload = upload(tmp_dir)

      missing =
        post(conn, ~p"/practice/assess", %{"kind" => "word", "audio" => upload})

      assert json_response(missing, 422)["error"]["code"] == "missing_target"

      unknown =
        post(conn, ~p"/practice/assess", %{
          "kind" => "word",
          "target_id" => "999999",
          "audio" => upload(tmp_dir)
        })

      assert json_response(unknown, 404)["error"]["code"] == "target_not_found"

      non_integer =
        post(conn, ~p"/practice/assess", %{
          "kind" => "word",
          "target_id" => "abc",
          "audio" => upload(tmp_dir)
        })

      assert json_response(non_integer, 404)["error"]["code"] == "target_not_found"
    end

    test "rejects draft, custom and unknown sentences", %{conn: conn, tmp_dir: tmp_dir} do
      draft_story = story_fixture(%{status: "draft", hsk_level: 1})
      draft_chapter = chapter_fixture(draft_story)
      draft_sentence = sentence_fixture(draft_chapter, %{zh_text: "草稿。"})

      custom_story = story_fixture(%{status: "published", source: "custom", hsk_level: 1})
      custom_chapter = chapter_fixture(custom_story)
      custom_sentence = sentence_fixture(custom_chapter, %{zh_text: "自定义。"})

      for target_id <- [draft_sentence.id, custom_sentence.id, 999_999, "abc"] do
        conn =
          post(conn, ~p"/practice/assess", %{
            "kind" => "sentence",
            "target_id" => target_id,
            "audio" => upload(tmp_dir)
          })

        assert json_response(conn, 404)["error"]["code"] == "target_not_found"
      end

      assert Repo.aggregate(LanguageApp.Practice.Attempt, :count) == 0
    end

    test "rejects unsupported practice kinds", %{conn: conn, tmp_dir: tmp_dir} do
      entry = word_entry()
      upload = upload(tmp_dir)

      conn =
        post(conn, ~p"/practice/assess", assess_params(entry, upload, %{"kind" => "paragraph"}))

      assert json_response(conn, 422)["error"]["code"] == "unsupported_kind"
    end
  end

  describe "successful assessment" do
    setup :register_and_log_in_user

    test "persists attempt + syllables, returns payload, and stores no audio", %{
      conn: conn,
      user: user,
      tmp_dir: tmp_dir
    } do
      entry = word_entry()
      upload = upload(tmp_dir, "raw-audio-bytes", "nihao.webm", "audio/webm;codecs=opus")
      uploads_before = Path.wildcard(Path.join(Local.root(), "**/*"))

      conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))

      payload = json_response(conn, 200)
      assert is_integer(payload["attempt_id"])
      assert payload["assessable"] == true
      assert payload["kind"] == "word"
      assert payload["text"] == "你好"
      assert payload["scores"]["overall"] == 86
      assert payload["scores"]["tone"] == 88
      assert length(payload["syllables"]) == 2

      [you, hao] = payload["syllables"]
      assert you["index"] == 0
      assert you["hanzi"] == "你"
      assert you["citation_pinyin"] == "nǐ"
      assert you["surface_pinyin"] == "ní"
      assert you["policy_outcome"] == "accepted_variant"
      assert you["copy"] =~ "Third-tone sandhi accepted"
      assert hao["policy_outcome"] == "exact"
      assert payload["sandhi_notes"] == ["Third-tone sandhi: nǐ hǎo → ní hǎo"]
      assert payload["test_mode"] == true
      refute Map.has_key?(payload, "audio")
      refute inspect(payload) =~ "raw-audio-bytes"

      attempt = Practice.get_attempt(user.id, payload["attempt_id"])
      assert attempt.text == "你好"
      assert attempt.kind == "word"
      assert attempt.assessable == true
      assert attempt.provider_request_id == "fake-nihao"
      assert Enum.map(attempt.syllable_results, & &1.hanzi) == ["你", "好"]

      assert Enum.map(attempt.syllable_results, & &1.policy_outcome) == [
               "accepted_variant",
               "exact"
             ]

      [call] = Fake.calls()
      assert call.audio == "raw-audio-bytes"
      assert call.text == "你好"
      assert call.opts[:filename] == "nihao.webm"
      assert call.opts[:content_type] == "audio/webm"
      assert call.opts[:task] == "isolated_word"
      assert call.opts[:idempotency_key] == attempt.idempotency_key

      assert Path.wildcard(Path.join(Local.root(), "**/*")) == uploads_before
      refute File.exists?(upload.path)
    end

    test "accepts an application/json Accept header (browser fetch)", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      entry = word_entry()

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> post(~p"/practice/assess", assess_params(entry, upload(tmp_dir)))

      payload = json_response(conn, 200)
      assert payload["assessable"] == true
      assert payload["attempt_id"]
    end

    test "emits assess telemetry without audio or key", %{conn: conn, tmp_dir: tmp_dir} do
      handler_id = "practice-assess-telemetry-#{System.unique_integer([:positive])}"
      parent = self()

      :ok =
        :telemetry.attach(
          handler_id,
          [:language_app, :practice, :assess],
          fn event, measurements, metadata, _config ->
            send(parent, {:telemetry, event, measurements, metadata})
          end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      entry = word_entry()

      conn =
        post(
          conn,
          ~p"/practice/assess",
          assess_params(entry, upload(tmp_dir, "secret-audio-bytes"))
        )

      assert json_response(conn, 200)["attempt_id"]

      assert_receive {:telemetry, [:language_app, :practice, :assess], measurements, metadata}

      assert measurements.status == "assessable"
      assert measurements.credits == 1
      assert measurements.test? == true
      assert metadata.provider == "toneperfect"
      assert metadata.kind == "word"
      assert metadata.engine_route == "primary"
      assert is_integer(metadata.attempt_id)
      refute inspect({measurements, metadata}) =~ "secret-audio-bytes"
      refute inspect({measurements, metadata}) =~ "tp_test"
    end

    test "accepts webm/ogg/mp4/m4a/wav/mpeg content types", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      entry = word_entry(%{simplified: "不是", pinyin: "bùshì"})

      types = [
        {"audio/ogg", "recording.ogg"},
        {"audio/mp4", "recording.m4a"},
        {"audio/m4a", "recording.m4a"},
        {"audio/wav", "recording.wav"},
        {"audio/mpeg", "recording.mp3"}
      ]

      Fake.set(assess: List.duplicate(Fake.fixture(:bushi), length(types)))

      for {content_type, filename} <- types do
        upload = upload(tmp_dir, "bytes", filename, content_type)
        conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))
        assert json_response(conn, 200)["attempt_id"]
      end
    end

    test "assesses a sentence with connected_speech, punctuation and character/token mapping", %{
      conn: conn,
      user: user,
      tmp_dir: tmp_dir
    } do
      sentence = sentence_fixture_for_practice()
      upload = upload(tmp_dir, "sentence-audio", "sentence.webm", "audio/webm")

      conn =
        post(conn, ~p"/practice/assess", %{
          "kind" => "sentence",
          "target_id" => sentence.id,
          "audio" => upload
        })

      payload = json_response(conn, 200)

      assert payload["kind"] == "sentence"
      assert payload["sentence_id"] == sentence.id
      assert payload["text"] == "你好，世界！"
      assert payload["assessable"] == true
      assert payload["scores"]["fluency"] == 89
      assert payload["scores"]["tone"] == 86
      assert length(payload["syllables"]) == 4

      assert Enum.any?(payload["sandhi_notes"], &(&1 =~ "Third-tone sandhi"))

      assert [c0, c1, c2, c3] = payload["characters"]
      assert Enum.map(payload["characters"], & &1["hanzi"]) == ["你", "好", "世", "界"]
      assert Enum.map(payload["characters"], & &1["grapheme_index"]) == [0, 1, 3, 4]
      assert Enum.map(payload["characters"], & &1["token_surface"]) == ["你好", "你好", "世界", "世界"]
      assert Enum.map(payload["characters"], & &1["token_position"]) == [0, 0, 1, 1]
      assert Enum.map(payload["characters"], & &1["index"]) == [0, 1, 2, 3]
      assert c0["syllable"]["policy_outcome"] == "accepted_variant"
      assert c1["syllable"]["policy_outcome"] == "exact"
      assert c2["syllable"]["policy_outcome"] == "exact"
      assert c3["syllable"]["policy_outcome"] == "exact"
      refute Map.has_key?(payload, "audio")
      assert payload["test_mode"] == true

      [call] = Fake.calls()
      assert call.text == "你好，世界！"
      assert call.opts[:task] == "connected_speech"
      refute Keyword.has_key?(call.opts, :pinyin)
      assert call.audio == "sentence-audio"

      attempt = Practice.get_attempt(user.id, payload["attempt_id"])
      assert attempt.kind == "sentence"
      assert attempt.sentence_id == sentence.id
      assert attempt.dictionary_entry_id == nil
      assert attempt.task == "connected_speech"
      assert attempt.text == "你好，世界！"
      assert Enum.map(attempt.syllable_results, & &1.hanzi) == ["你", "好", "世", "界"]
    end

    test "sentence different_content and incomplete_reading return friendly payloads", %{
      conn: conn,
      user: user,
      tmp_dir: tmp_dir
    } do
      sentence = sentence_fixture_for_practice()

      Fake.set(
        assess: [
          {:error,
           {:toneperfect, :different_content,
            %{status: 422, code: "different_content", message: "different"}}}
        ]
      )

      different =
        post(conn, ~p"/practice/assess", %{
          "kind" => "sentence",
          "target_id" => sentence.id,
          "audio" => upload(tmp_dir, "audio-1")
        })

      different_payload = json_response(different, 200)
      assert different_payload["assessable"] == false
      assert different_payload["reason"] == "different_content"
      assert different_payload["message"] =~ "different text"
      assert Enum.all?(Map.values(different_payload["scores"]), &is_nil/1)

      attempt = Practice.get_attempt(user.id, different_payload["attempt_id"])
      assert attempt.assessable == false
      assert attempt.reason == "different_content"
      assert attempt.sentence_id == sentence.id

      Fake.set(
        assess: [
          %{
            assessable?: false,
            reason: "incomplete_reading",
            scores: %{
              overall: nil,
              pronunciation: nil,
              initial: nil,
              final: nil,
              tone: nil,
              fluency: nil,
              integrity: nil
            }
          }
        ]
      )

      incomplete =
        post(conn, ~p"/practice/assess", %{
          "kind" => "sentence",
          "target_id" => sentence.id,
          "audio" => upload(tmp_dir, "audio-2")
        })

      incomplete_payload = json_response(incomplete, 200)
      assert incomplete_payload["assessable"] == false
      assert incomplete_payload["reason"] == "incomplete_reading"
      assert incomplete_payload["message"] =~ "whole text"
      assert Enum.all?(Map.values(incomplete_payload["scores"]), &is_nil/1)
    end

    test "unassessable results return a friendly payload and no scores", %{
      conn: conn,
      user: user,
      tmp_dir: tmp_dir
    } do
      Fake.set(assess: [Fake.fixture(:unassessable)])
      entry = word_entry()
      upload = upload(tmp_dir)

      conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))
      payload = json_response(conn, 200)

      assert payload["assessable"] == false
      assert payload["reason"] == "no_speech"
      assert payload["message"] =~ "didn't hear anything"
      assert Enum.all?(Map.values(payload["scores"]), &is_nil/1)
      assert payload["sandhi_notes"] == []

      attempt = Practice.get_attempt(user.id, payload["attempt_id"])
      assert attempt.assessable == false
      assert attempt.reason == "no_speech"
      assert attempt.credits == 0
    end
  end

  describe "errors and limits" do
    setup :register_and_log_in_user

    test "maps provider errors to safe statuses and never leaks internals", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      Fake.set(assess: [Fake.error_fixture(:insufficient_credits)])
      entry = word_entry()

      log =
        capture_log(fn ->
          first =
            conn
            |> recycle()
            |> log_in_user(user_fixture())
            |> post(~p"/practice/assess", assess_params(entry, upload(tmp_dir)))

          body1 = json_response(first, 503)
          assert body1["error"]["code"] == "practice_unavailable"
          refute inspect(body1) =~ "toneperfect"
          refute inspect(body1) =~ "insufficient_credits"
          refute inspect(body1) =~ "tp_test"

          Fake.set(assess: [Fake.error_fixture(:invalid_audio)])
          user = user_fixture()

          second =
            build_conn()
            |> log_in_user(user)
            |> post(~p"/practice/assess", assess_params(entry, upload(tmp_dir)))

          body2 = json_response(second, 422)
          assert body2["error"]["code"] == "invalid_audio"
          refute inspect(body2) =~ "toneperfect"
        end)

      assert log =~ "practice assessment error"
      assert log =~ "status=402"
      refute log =~ "tp_test"
    end

    test "returns 429 with retry info when rate limited", %{
      conn: conn,
      user: user,
      tmp_dir: tmp_dir
    } do
      original = Application.get_env(:language_app, Practice)

      on_exit(fn -> Application.put_env(:language_app, Practice, original) end)

      Application.put_env(
        :language_app,
        Practice,
        Keyword.merge(original || [], rate_limit: 1, rate_window_ms: 60_000)
      )

      entry = word_entry()
      upload1 = upload(tmp_dir)
      upload2 = upload(tmp_dir)

      conn1 =
        conn
        |> post(~p"/practice/assess", assess_params(entry, upload1))

      assert json_response(conn1, 200)["attempt_id"]

      conn2 =
        conn
        |> recycle()
        |> log_in_user(user)
        |> post(~p"/practice/assess", assess_params(entry, upload2))

      body = json_response(conn2, 429)
      assert body["error"]["code"] == "rate_limited"
      assert is_integer(body["error"]["retry_after_ms"])
      assert body["error"]["retry_after_ms"] > 0
      assert get_resp_header(conn2, "retry-after") |> hd() =~ ~r/^\d+$/
    end

    test "returns 503 practice_busy when the concurrency gate is full", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      on_exit(fn -> Concurrency.reset() end)
      Concurrency.reset()
      assert :ok = Concurrency.acquire()
      assert :ok = Concurrency.acquire()

      entry = word_entry()

      busy_conn =
        conn
        |> post(~p"/practice/assess", assess_params(entry, upload(tmp_dir)))

      body = json_response(busy_conn, 503)
      assert body["error"]["code"] == "practice_busy"
      assert body["error"]["message"] =~ "busy"

      Concurrency.reset()

      ok_conn =
        conn
        |> recycle()
        |> log_in_user(user_fixture())
        |> post(~p"/practice/assess", assess_params(entry, upload(tmp_dir)))

      assert json_response(ok_conn, 200)["attempt_id"]
    end

    test "returns 503 practice_unavailable when assessment is disabled", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      original = Application.get_env(:language_app, Assessment)
      original_env = System.get_env("TONEPERFECT_API_KEY")

      on_exit(fn ->
        Application.put_env(:language_app, Assessment, original)

        if original_env do
          System.put_env("TONEPERFECT_API_KEY", original_env)
        else
          System.delete_env("TONEPERFECT_API_KEY")
        end
      end)

      Application.put_env(
        :language_app,
        Assessment,
        Keyword.merge(original, adapter: Assessment.TonePerfect, api_key: nil)
      )

      System.delete_env("TONEPERFECT_API_KEY")

      entry = word_entry()
      upload = upload(tmp_dir)

      conn = post(conn, ~p"/practice/assess", assess_params(entry, upload))

      assert json_response(conn, 503)["error"]["code"] == "practice_unavailable"
    end

    test "returns 503 practice_unavailable for Spanish (assessment disabled)", %{
      conn: conn,
      tmp_dir: tmp_dir
    } do
      entry =
        dictionary_entry_fixture(%{
          language_code: "es",
          simplified: "hola",
          pinyin: "hola",
          definitions: ["hello"],
          hsk_level: 1
        })

      conn = put_session(conn, "language_code", "es")
      upload = upload(tmp_dir)

      response = post(conn, ~p"/practice/assess", assess_params(entry, upload))
      assert json_response(response, 503)["error"]["code"] == "practice_unavailable"
      assert Repo.aggregate(LanguageApp.Practice.Attempt, :count) == 0
    end
  end
end
