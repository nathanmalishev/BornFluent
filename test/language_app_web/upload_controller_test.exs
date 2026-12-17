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
    test "stores the uploaded body and returns the key", %{conn: conn, prefix: prefix} do
      key = "#{prefix}/nested/hello.txt"

      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put("/uploads/#{key}", "hello upload")

      assert json_response(conn, 201) == %{"key" => key}
      assert File.read!(Path.join(Local.root(), key)) == "hello upload"
      assert Storage.signed_get_url(key) == "/uploads/#{key}"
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
    test "serves stored files and supports Range requests", %{
      conn: conn,
      prefix: prefix
    } do
      key = "#{prefix}/audio.txt"
      {:ok, ^key} = Storage.put(key, "0123456789", "text/plain")

      conn = get(conn, "/uploads/#{key}")
      assert response(conn, 200) == "0123456789"
      assert get_resp_header(conn, "accept-ranges") == ["bytes"]

      range_conn =
        build_conn()
        |> put_req_header("range", "bytes=0-3")
        |> get("/uploads/#{key}")

      assert response(range_conn, 206) == "0123"
    end

    test "returns 404 for missing files", %{conn: conn, prefix: prefix} do
      conn = get(conn, "/uploads/#{prefix}/missing.txt")
      assert response(conn, 404)
    end

    test "serves tracked seed audio with Range requests from priv/static/uploads" do
      key = "seed/audio/hsk1-1/chapter-1/sentence-1.mp3"
      file_path = Local.path_for(key)
      assert File.exists?(file_path)
      size = File.stat!(file_path).size
      assert size > 100

      # Unranged GET returns the full MP3 with correct content type.
      full_conn = get(build_conn(), "/uploads/#{key}")
      assert response(full_conn, 200) == File.read!(file_path)
      assert get_resp_header(full_conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(full_conn, "accept-ranges") == ["bytes"]

      # Range GET (what iOS/Safari audio sends) returns 206 partial content.
      range_conn =
        build_conn()
        |> put_req_header("range", "bytes=0-99")
        |> get("/uploads/#{key}")

      body = response(range_conn, 206)
      assert byte_size(body) == 100
      assert body == binary_part(File.read!(file_path), 0, 100)
      assert get_resp_header(range_conn, "content-type") == ["audio/mpeg"]
      assert get_resp_header(range_conn, "content-range") == ["bytes 0-99/#{size}"]
    end

    test "uploads static plug is mounted before the root static plug (dev reloading guard)" do
      # In dev the root Plug.Static plug sets `raise_on_missing_only: true` and
      # raises InvalidPathError for existing files under priv/static that are not
      # in `:only` (including /uploads/seed/...). The /uploads plug must be
      # declared first so uploads are served before the root plug sees them.
      source = File.read!("lib/language_app_web/endpoint.ex")
      {uploads_pos, _} = :binary.match(source, "at: \"/uploads\"")
      {root_pos, _} = :binary.match(source, "at: \"/\"")
      assert uploads_pos < root_pos
    end
  end

  describe "when a non-local adapter (R2) is configured" do
    test "PUT /uploads/*path returns 404", %{conn: conn, prefix: prefix} do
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

      conn =
        conn
        |> put_req_header("content-type", "text/plain")
        |> put("/uploads/#{prefix}/denied.txt", "nope")

      assert response(conn, 404)
      refute File.exists?(Path.join(Local.root(), "#{prefix}/denied.txt"))
    end
  end
end
