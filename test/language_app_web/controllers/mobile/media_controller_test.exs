defmodule LanguageAppWeb.Mobile.MediaControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local

  setup do
    tmp_root =
      Path.join(System.tmp_dir!(), "mobile-media-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_root)

    original = Application.get_env(:language_app, LanguageApp.Storage, [])
    local = Keyword.get(original, :local, [])

    Application.put_env(
      :language_app,
      LanguageApp.Storage,
      original
      |> Keyword.put(:adapter, Local)
      |> Keyword.put(:local, Keyword.put(local, :root, tmp_root))
    )

    on_exit(fn ->
      Application.put_env(:language_app, LanguageApp.Storage, original)
      File.rm_rf(tmp_root)
    end)

    write_file(tmp_root, "seed/audio/test.mp3", "0123456789")
    write_file(tmp_root, "ru/seed/audio/test.mp3", "ru-audio")
    write_file(tmp_root, "es/seed/audio/test-es.mp3", "es-audio")
    write_file(tmp_root, "fr/seed/audio/test-fr.mp3", "fr-audio")
    write_file(tmp_root, "seed/covers/test.svg", "<svg></svg>")
    write_file(tmp_root, "seed/image.png", <<137, 80, 78, 71>>)

    %{tmp_root: tmp_root}
  end

  describe "GET /api/v1/media/*key (Local)" do
    test "serves a full seed file unauthenticated with immutable caching and CORS" do
      conn = get(build_conn(), "/api/v1/media/seed/audio/test.mp3")

      assert conn.status == 200
      assert conn.resp_body == "0123456789"
      assert get_resp_header(conn, "accept-ranges") == ["bytes"]
      assert get_resp_header(conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(conn, "content-length") == ["10"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end

    test "serves Russian seed media unauthenticated" do
      conn = get(build_conn(), "/api/v1/media/ru/seed/audio/test.mp3")

      assert conn.status == 200
      assert conn.resp_body == "ru-audio"
      assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    end

    test "serves Spanish seed media unauthenticated" do
      conn = get(build_conn(), "/api/v1/media/es/seed/audio/test-es.mp3")

      assert conn.status == 200
      assert conn.resp_body == "es-audio"
      assert get_resp_header(conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    end

    test "serves French seed media unauthenticated" do
      conn = get(build_conn(), "/api/v1/media/fr/seed/audio/test-fr.mp3")

      assert conn.status == 200
      assert conn.resp_body == "fr-audio"
      assert get_resp_header(conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    end

    test "supports HEAD with headers and no body" do
      conn = head(build_conn(), "/api/v1/media/seed/audio/test.mp3")

      assert conn.status == 200
      assert conn.resp_body in ["", nil]
      assert get_resp_header(conn, "accept-ranges") == ["bytes"]
      assert get_resp_header(conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(conn, "content-length") == ["10"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    end

    test "supports Range start-end, start-, -suffix, and clamps end" do
      range =
        build_conn()
        |> put_req_header("range", "bytes=0-3")
        |> get("/api/v1/media/seed/audio/test.mp3")

      assert range.status == 206
      assert range.resp_body == "0123"
      assert get_resp_header(range, "content-range") == ["bytes 0-3/10"]
      assert get_resp_header(range, "content-length") == ["4"]
      assert get_resp_header(range, "content-type") == ["audio/mpeg"]
      assert get_resp_header(range, "accept-ranges") == ["bytes"]

      open =
        build_conn()
        |> put_req_header("range", "bytes=5-")
        |> get("/api/v1/media/seed/audio/test.mp3")

      assert open.status == 206
      assert open.resp_body == "56789"
      assert get_resp_header(open, "content-range") == ["bytes 5-9/10"]

      suffix =
        build_conn()
        |> put_req_header("range", "bytes=-3")
        |> get("/api/v1/media/seed/audio/test.mp3")

      assert suffix.status == 206
      assert suffix.resp_body == "789"
      assert get_resp_header(suffix, "content-range") == ["bytes 7-9/10"]

      clamped =
        build_conn()
        |> put_req_header("range", "bytes=5-999")
        |> get("/api/v1/media/seed/audio/test.mp3")

      assert clamped.status == 206
      assert clamped.resp_body == "56789"
      assert get_resp_header(clamped, "content-range") == ["bytes 5-9/10"]
    end

    test "rejects invalid ranges with 416 + Content-Range + envelope" do
      for range <- [
            "bytes=10-",
            "bytes=5-3",
            "bytes=0-1,2-3",
            "bytes=abc",
            "bytes=-0",
            "items=0-1"
          ] do
        conn =
          build_conn()
          |> put_req_header("range", range)
          |> get("/api/v1/media/seed/audio/test.mp3")

        assert conn.status == 416, "expected 416 for #{range}"
        assert get_resp_header(conn, "content-range") == ["bytes */10"]
        assert get_resp_header(conn, "accept-ranges") == ["bytes"]
        assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

        body = json_response(conn, 416)
        assert body["error"]["code"] == "range_not_satisfiable"
      end
    end

    test "serves correct MIME types for mp3, svg, and png" do
      assert get_resp_header(
               get(build_conn(), "/api/v1/media/seed/audio/test.mp3"),
               "content-type"
             ) == [
               "audio/mpeg"
             ]

      assert get_resp_header(
               get(build_conn(), "/api/v1/media/seed/covers/test.svg"),
               "content-type"
             ) == [
               "image/svg+xml"
             ]

      assert get_resp_header(get(build_conn(), "/api/v1/media/seed/image.png"), "content-type") ==
               [
                 "image/png"
               ]
    end

    test "returns a 404 envelope for a missing seed file" do
      conn = get(build_conn(), "/api/v1/media/seed/audio/missing.mp3")
      assert conn.status == 404
      assert json_response(conn, 404)["error"]["code"] == "not_found"
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end

    test "rejects traversal and malformed keys" do
      paths = [
        "/api/v1/media/..%2F..%2Fpackage.json",
        "/api/v1/media/seed/%2e%2e%2fpackage.json",
        "/api/v1/media/seed/../package.json",
        "/api/v1/media/seed/%5c..%5cpackage.json",
        "/api/v1/media/seed\\..\\package.json",
        "/api/v1/media/seed/audio%00.mp3",
        "/api/v1/media/seed%2F%2Faudio/test.mp3",
        "/api/v1/media/seed/%2e/test.mp3"
      ]

      for path <- paths do
        conn = get(build_conn(), path)

        assert conn.status in [400, 403, 404],
               "expected rejection for #{path}, got #{conn.status}"

        assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
        body = json_response(conn, conn.status)
        assert body["error"]["code"] in ["invalid_request", "not_found"]
      end
    end
  end

  describe "non-seed media allowlist" do
    test "allows keys referenced by a published custom story", %{tmp_root: tmp_root} do
      write_file(tmp_root, "custom/covers/published.svg", "<svg/>")
      write_file(tmp_root, "custom/audio/published/chapter-1.mp3", "xyz")

      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          cover_image_url: "custom/covers/published.svg"
        })

      chapter =
        chapter_fixture(story, %{
          position: 0,
          audio_url: "custom/audio/published/chapter-1.mp3"
        })

      sentence =
        sentence_fixture(chapter, %{
          position: 0,
          audio_url: "custom/audio/published/sentence-1.mp3",
          english_audio_url: "custom/audio/published/sentence-1-en.mp3"
        })

      write_file(tmp_root, "custom/audio/published/sentence-1.mp3", "abc")
      write_file(tmp_root, "custom/audio/published/sentence-1-en.mp3", "en")

      cover_conn = get(build_conn(), "/api/v1/media/custom/covers/published.svg")
      assert cover_conn.status == 200
      assert cover_conn.resp_body == "<svg/>"
      assert get_resp_header(cover_conn, "cache-control") == ["public, max-age=300"]

      chapter_conn = get(build_conn(), "/api/v1/media/custom/audio/published/chapter-1.mp3")
      assert chapter_conn.status == 200
      assert chapter_conn.resp_body == "xyz"

      sent_conn = get(build_conn(), "/api/v1/media/custom/audio/published/sentence-1.mp3")
      assert sent_conn.status == 200
      assert sent_conn.resp_body == "abc"

      en_conn = get(build_conn(), "/api/v1/media/custom/audio/published/sentence-1-en.mp3")
      assert en_conn.status == 200
      assert en_conn.resp_body == "en"

      assert sentence.id
    end

    test "allows dictionary entry audio keys and rejects unavailable custom keys", %{
      tmp_root: tmp_root
    } do
      write_file(tmp_root, "audio/words/custom.mp3", "word-audio")

      _entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1,
          audio_url: "audio/words/custom.mp3"
        })

      conn = get(build_conn(), "/api/v1/media/audio/words/custom.mp3")
      assert conn.status == 200
      assert conn.resp_body == "word-audio"
      assert get_resp_header(conn, "cache-control") == ["public, max-age=300"]

      missing = get(build_conn(), "/api/v1/media/audio/words/unavailable.mp3")
      assert missing.status == 404
    end

    test "rejects draft custom-story media and unreferenced keys", %{tmp_root: tmp_root} do
      write_file(tmp_root, "custom/covers/draft.svg", "<svg/>")
      write_file(tmp_root, "custom/audio/draft.mp3", "draft")

      _draft =
        story_fixture(%{
          status: "draft",
          source: "custom",
          cover_image_url: "custom/covers/draft.svg"
        })

      draft_conn = get(build_conn(), "/api/v1/media/custom/covers/draft.svg")
      assert draft_conn.status == 404
      assert json_response(draft_conn, 404)["error"]["code"] == "not_found"

      unreferenced = get(build_conn(), "/api/v1/media/custom/audio/draft.mp3")
      assert unreferenced.status == 404
    end

    test "rejects path traversal for non-seed keys", %{tmp_root: tmp_root} do
      write_file(tmp_root, "custom/secret.txt", "secret")
      conn = get(build_conn(), "/api/v1/media/custom/%2e%2e/secret.txt")
      assert conn.status in [400, 403, 404]
    end
  end

  describe "remote storage adapter" do
    setup do
      original = Application.get_env(:language_app, LanguageApp.Storage, [])

      Application.put_env(
        :language_app,
        LanguageApp.Storage,
        Keyword.put(original, :adapter, LanguageApp.StorageStub)
      )

      on_exit(fn -> Application.put_env(:language_app, LanguageApp.Storage, original) end)
      :ok
    end

    test "GET redirects to a presigned URL without caching the redirect" do
      conn = get(build_conn(), "/api/v1/media/seed/audio/test.mp3")

      assert conn.status == 302
      assert get_resp_header(conn, "location") == ["https://stub.test/seed/audio/test.mp3"]
      assert get_resp_header(conn, "accept-ranges") == ["bytes"]
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end

    test "HEAD returns metadata headers without following a GET-signed redirect" do
      conn = head(build_conn(), "/api/v1/media/seed/audio/test.mp3")

      assert conn.status == 200
      assert conn.resp_body in ["", nil]
      assert get_resp_header(conn, "location") == []
      assert get_resp_header(conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(conn, "content-length") == ["123"]
      assert get_resp_header(conn, "etag") == [~s("stub-etag")]
      assert get_resp_header(conn, "accept-ranges") == ["bytes"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end

    test "HEAD returns a 404 envelope for a missing remote object without redirecting" do
      original_missing = Application.get_env(:language_app, :storage_stub_missing)

      on_exit(fn ->
        case original_missing do
          nil -> Application.delete_env(:language_app, :storage_stub_missing)
          value -> Application.put_env(:language_app, :storage_stub_missing, value)
        end
      end)

      Application.put_env(:language_app, :storage_stub_missing, ["seed/audio/missing.mp3"])

      conn = head(build_conn(), "/api/v1/media/seed/audio/missing.mp3")

      assert conn.status == 404
      assert get_resp_header(conn, "location") == []
      assert [content_type | _] = get_resp_header(conn, "content-type")
      assert content_type =~ "application/json"
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end

    test "HEAD maps remote metadata errors to a generic 503 without leaking details" do
      original_error = Application.get_env(:language_app, :storage_stub_head_error)

      on_exit(fn ->
        case original_error do
          nil -> Application.delete_env(:language_app, :storage_stub_head_error)
          value -> Application.put_env(:language_app, :storage_stub_head_error, value)
        end
      end)

      Application.put_env(:language_app, :storage_stub_head_error, true)

      conn = head(build_conn(), "/api/v1/media/seed/audio/test.mp3")

      assert conn.status == 503
      assert get_resp_header(conn, "location") == []
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end
  end

  defp write_file(root, key, contents) do
    path = Path.join(root, Storage.validate_key!(key))
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end
end
