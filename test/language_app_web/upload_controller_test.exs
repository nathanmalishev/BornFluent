defmodule LanguageAppWeb.UploadControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local

  setup do
    prefix = "test-upload-#{System.unique_integer([:positive])}"

    on_exit(fn ->
      File.rm_rf(Path.join(Local.root(), prefix))
    end)

    %{prefix: prefix}
  end

  describe "PUT /uploads/*path (local storage adapter)" do
    test "stores the uploaded body when given a valid signed PUT URL", %{
      conn: conn,
      prefix: prefix
    } do
      key = "#{prefix}/nested/hello.txt"
      url = Storage.signed_put_url(key, content_type: "text/plain")

      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put(url, "hello upload")

      assert json_response(conn, 201) == %{"key" => key}
      assert File.read!(Path.join(Local.root(), key)) == "hello upload"

      get_url = Storage.signed_get_url(key)
      get_conn = get(build_conn(), get_url)
      assert response(get_conn, 200) == "hello upload"
    end

    test "rejects unsigned or tampered PUT URLs", %{conn: conn, prefix: prefix} do
      key = "#{prefix}/denied.txt"

      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put("/uploads/#{key}", "nope")

      assert json_response(conn, 403) == %{"error" => "invalid or expired signature"}
      refute File.exists?(Path.join(Local.root(), key))

      tampered =
        Storage.signed_put_url(key)
        |> URI.parse()
        |> Map.put(:query, "expires=9999999999&signature=#{String.duplicate("0", 64)}")
        |> URI.to_string()

      tampered_conn =
        build_conn()
        |> put_req_header("content-type", "text/plain")
        |> put(tampered, "nope")

      assert json_response(tampered_conn, 403) == %{"error" => "invalid or expired signature"}
      refute File.exists?(Path.join(Local.root(), key))
    end

    test "rejects expired PUT URLs", %{conn: conn, prefix: prefix} do
      key = "#{prefix}/expired.txt"

      url =
        Storage.signed_put_url(key,
          now: DateTime.add(DateTime.utc_now(), -7200, :second),
          expires_in: 60
        )

      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put(url, "nope")

      assert json_response(conn, 403) == %{"error" => "invalid or expired signature"}
      refute File.exists?(Path.join(Local.root(), key))
    end

    test "enforces signed content-type on PUT", %{conn: conn, prefix: prefix} do
      key = "#{prefix}/image.jpg"
      url = Storage.signed_put_url(key, content_type: "image/jpeg")

      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put(url, "nope")

      assert json_response(conn, 403) == %{"error" => "invalid or expired signature"}
      refute File.exists?(Path.join(Local.root(), key))
    end

    test "returns 400 for invalid keys", %{conn: conn, prefix: prefix} do
      # A decoded path containing traversal segments is rejected by Storage.validate_key!/1
      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put("/uploads/#{prefix}/%2e%2e/escape.txt", "nope")

      assert json_response(conn, 400) == %{"error" => "invalid key"}
      refute File.exists?(Path.join(Local.root(), "escape.txt"))
    end
  end

  describe "GET /uploads/*path" do
    test "serves stored files for valid signed GET URLs and supports Range requests", %{
      conn: conn,
      prefix: prefix
    } do
      key = "#{prefix}/audio.txt"
      {:ok, ^key} = Storage.put(key, "0123456789", "text/plain")
      url = Storage.signed_get_url(key)

      conn = get(conn, url)
      assert response(conn, 200) == "0123456789"
      assert get_resp_header(conn, "accept-ranges") == ["bytes"]
      assert get_resp_header(conn, "cache-control") == ["public, max-age=0, must-revalidate"]

      range_conn =
        build_conn()
        |> put_req_header("range", "bytes=0-3")
        |> get(url)

      assert response(range_conn, 206) == "0123"
      assert get_resp_header(range_conn, "content-range") == ["bytes 0-3/10"]
    end

    test "rejects unsigned, tampered, and expired GET URLs", %{conn: conn, prefix: prefix} do
      key = "#{prefix}/private.txt"
      {:ok, ^key} = Storage.put(key, "secret", "text/plain")

      assert response(get(conn, "/uploads/#{key}"), 403) == ""

      tampered =
        Storage.signed_get_url(key)
        |> URI.parse()
        |> Map.put(:query, "expires=9999999999&signature=#{String.duplicate("0", 64)}")
        |> URI.to_string()

      assert response(get(build_conn(), tampered), 403) == ""

      expired =
        Storage.signed_get_url(key,
          now: DateTime.add(DateTime.utc_now(), -7200, :second),
          expires_in: 60,
          cache_window: 0
        )

      assert response(get(build_conn(), expired), 403) == ""
    end

    test "returns 404 for missing files with valid signatures", %{conn: conn, prefix: prefix} do
      url = Storage.signed_get_url("#{prefix}/missing.txt")
      conn = get(conn, url)
      assert response(conn, 404)
    end

    test "serves percent-encoded unicode keys with valid signatures", %{
      conn: conn,
      prefix: prefix
    } do
      key = "#{prefix}/你好 世界.txt"
      {:ok, ^key} = Storage.put(key, "unicode", "text/plain")

      conn = get(conn, Storage.signed_get_url(key))
      assert response(conn, 200) == "unicode"
    end

    test "serves tracked seed audio with Range requests from priv/static/uploads" do
      key = "seed/audio/hsk1-1/chapter-1/sentence-1.mp3"
      file_path = Local.path_for(key)
      assert File.exists?(file_path)
      size = File.stat!(file_path).size
      assert size > 100
      url = Storage.signed_get_url(key)

      # Unranged GET returns the full MP3 with correct content type.
      full_conn = get(build_conn(), url)
      assert response(full_conn, 200) == File.read!(file_path)
      assert get_resp_header(full_conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(full_conn, "accept-ranges") == ["bytes"]

      # Range GET (what iOS/Safari audio sends) returns 206 partial content.
      range_conn =
        build_conn()
        |> put_req_header("range", "bytes=0-99")
        |> get(url)

      body = response(range_conn, 206)
      assert byte_size(body) == 100
      assert body == binary_part(File.read!(file_path), 0, 100)
      assert get_resp_header(range_conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(range_conn, "content-range") == ["bytes 0-99/#{size}"]
    end

    test "uploads are never mounted as unauthenticated static files" do
      source = File.read!("lib/language_app_web/endpoint.ex")
      refute source =~ "at: \"/uploads\""
      assert source =~ "LanguageAppWeb.Static"
    end
  end

  describe "when a non-local adapter (R2) is configured" do
    test "PUT and GET /uploads/*path return 404", %{conn: conn, prefix: prefix} do
      old_config = Application.get_env(:language_app, Storage)

      on_exit(fn ->
        Application.put_env(:language_app, Storage, old_config)
      end)

      Application.put_env(:language_app, Storage,
        adapter: LanguageApp.Storage.R2,
        r2: [
          account_id: "acct",
          bucket: "bucket",
          access_key_id: "key",
          secret_access_key: "secret"
        ]
      )

      key = "#{prefix}/denied.txt"

      put_conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put("/uploads/#{key}", "nope")

      assert response(put_conn, 404)
      refute File.exists?(Path.join(Local.root(), key))

      get_conn = get(build_conn(), "/uploads/#{key}")
      assert response(get_conn, 404)
    end
  end
end
